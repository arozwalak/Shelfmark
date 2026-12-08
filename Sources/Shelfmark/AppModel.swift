import Foundation
import Observation
import ShelfmarkCore

/// A scan that starts only after the user confirms the volume.
struct PendingScan {
  var source: Source
  var root: URL
}

/// The screen that the detail column shows.
enum Screen { case browse, search, duplicates }

/// The state of the window and the actions of the user.
///
/// All catalog and file system calls go to threads that can block. The main thread stays free.
@MainActor @Observable
final class AppModel {
  private(set) var sources: [Source] = []
  /// The folders of the connected sources. A source that is not here is offline.
  private(set) var roots: [Int64: URL] = [:]
  private(set) var progress: [Int64: ScanProgress] = [:]
  /// The results of the scans that finished after the app started.
  private(set) var reports: [Int64: ScanReport] = [:]
  private(set) var removing: Set<Int64> = []
  /// The errors that the user did not see yet.
  private(set) var errors: [String] = []
  var selectedID: Int64?
  var pendingScan: PendingScan?
  var screen: Screen = .browse

  private var scans: [Int64: Task<ScanReport, any Error>] = [:]
  private var refreshCount = 0

  private let registry: any SourceRegistry
  private let browser: any CatalogBrowser
  private let search: any CatalogSearch
  private let duplicates: any DuplicateReader
  private let hasher: any FullHasher
  private let scanner: SourceScanner
  private let identifier: SourceIdentifier
  /// The store of the preview files.
  let previews: any PreviewStore
  private let dataFolder: URL
  private let executor = BlockingExecutor()

  init(
    registry: any SourceRegistry, browser: any CatalogBrowser, search: any CatalogSearch,
    duplicates: any DuplicateReader, hasher: any FullHasher,
    scanner: SourceScanner, identifier: SourceIdentifier, dataFolder: URL,
    previews: any PreviewStore
  ) {
    self.registry = registry
    self.browser = browser
    self.search = search
    self.duplicates = duplicates
    self.hasher = hasher
    self.scanner = scanner
    self.identifier = identifier
    self.dataFolder = dataFolder
    self.previews = previews
  }

  var selectedSource: Source? { sources.first { $0.id == selectedID } }

  func isScanning(_ id: Int64) -> Bool { scans[id] != nil }

  func canScan(_ id: Int64) -> Bool {
    scans[id] == nil && !removing.contains(id) && sources.contains { $0.id == id }
  }

  func dismissError() {
    if !errors.isEmpty { errors.removeFirst() }
  }

  func show(_ error: any Error, _ action: String) {
    errors.append("\(action): \(Self.message(error))")
  }

  /// Reads the sources again and finds which of them are connected.
  func refresh() async {
    refreshCount += 1
    let current = refreshCount
    do {
      let registry = registry
      let found = try await background { try registry.sources() }
      guard current == refreshCount else { return }
      sources = found
      let identifier = identifier
      let connected = try await background {
        var roots: [Int64: URL] = [:]
        for source in found { roots[source.id] = identifier.connectedRoot(of: source) }
        return roots
      }
      guard current == refreshCount else { return }
      roots = connected
    } catch {
      show(error, "Shelfmark cannot read the catalog")
    }
  }

  func addSource(_ url: URL) {
    Task {
      do {
        let (registry, identifier) = (registry, identifier)
        let added = try await background {
          try registry.addSource(try identifier.draft(for: url))
        }
        await refresh()
        selectedID = added.id
      } catch {
        show(error, "Shelfmark cannot add “\(url.lastPathComponent)”")
      }
    }
  }

  /// Removes the catalog data of a source. It does not change the files of the source.
  func removeSource(_ source: Source) {
    let id = source.id
    guard removing.insert(id).inserted else { return }
    let scan = scans[id]
    scan?.cancel()
    Task {
      // The scan must stop before the catalog removes its data.
      _ = await scan?.result
      do {
        let registry = registry
        try await background { try registry.removeSource(id) }
        reports[id] = nil
        if selectedID == id { selectedID = nil }
      } catch {
        show(error, "Shelfmark cannot remove “\(source.name)”")
      }
      await refresh()
      removing.remove(id)
      // The removed source can leave preview files that no entry uses.
      await prunePreviewsIfIdle()
    }
  }

  /// Starts a scan. For some sources, it asks the user to confirm the volume first.
  func scan(_ source: Source) {
    guard canScan(source.id) else { return }
    guard identifier.needsConfirmation(source) else { return start(source, confirmedRoot: nil) }
    Task {
      do {
        let identifier = identifier
        let root = try await background { try Self.requireRoot(source, identifier) }
        pendingScan = PendingScan(source: source, root: root)
      } catch {
        show(error, "Shelfmark cannot scan “\(source.name)”")
      }
    }
  }

  func confirmScan(_ pending: PendingScan) {
    guard canScan(pending.source.id) else { return }
    start(pending.source, confirmedRoot: pending.root)
  }

  func cancelScan(_ id: Int64) {
    scans[id]?.cancel()
  }

  /// Gives the items of one folder. It gives nil if the catalog cannot be read.
  func children(sourceID: Int64, parentID: Int64?) async -> [Entry]? {
    do {
      let browser = browser
      return try await background {
        try browser.children(sourceID: sourceID, parentID: parentID)
      }
    } catch {
      show(error, "Shelfmark cannot read the folder")
      return nil
    }
  }

  /// Starts one page of a search off the main thread. The caller cancels the task.
  ///
  /// The caller waits for the result with a cancellation handler that cancels this task.
  func searchTask(_ query: SearchQuery, limit: Int, offset: Int) -> Task<[SearchHit], any Error> {
    let search = search
    return Task.detached(executorPreference: executor) {
      try search.search(query, limit: limit, offset: offset)
    }
  }

  /// Starts one page of the duplicate groups off the main thread. The caller cancels the task.
  func duplicateGroupsTask(
    minimumSize: Int64, limit: Int, offset: Int
  ) -> Task<[DuplicateGroup], any Error> {
    let duplicates = duplicates
    return Task.detached(executorPreference: executor) {
      try duplicates.duplicateGroups(minimumSize: minimumSize, limit: limit, offset: offset)
    }
  }

  /// Starts one verification with a full hash of each copy, away from the main thread.
  ///
  /// The roots are a snapshot. A volume that connects during the hash reads stays
  /// offline in this verification.
  func verifyTask(_ group: DuplicateGroup) -> Task<VerificationResult, any Error> {
    let roots = roots
    let verifier = DuplicateVerifier(hasher: hasher, rootOf: { roots[$0] })
    return Task.detached(executorPreference: executor) { try verifier.verify(group) }
  }

  /// Starts the check of which groups the user can verify now, away from the main thread.
  ///
  /// The check stats one file per copy. It runs once per page load. It is a
  /// snapshot, not a live state.
  func eligibilitiesTask(_ groups: [DuplicateGroup]) -> Task<[Bool], any Error> {
    let roots = roots
    return Task.detached(executorPreference: executor) {
      groups.map { Self.isEligible($0, roots: roots) }
    }
  }

  private nonisolated static func isEligible(
    _ group: DuplicateGroup, roots: [Int64: URL]
  ) -> Bool {
    !group.copies.isEmpty && group.copies.allSatisfy { copy in
      guard let root = roots[copy.entry.sourceID] else { return false }
      return DuplicateVerifier.hashableURL(of: copy, under: root) != nil
    }
  }

  /// Gives the URL of one result. It gives nil when the source is offline or the file is gone.
  func revealURL(of hit: SearchHit) -> URL? {
    guard let root = roots[hit.entry.sourceID] else { return nil }
    let url = root.appending(path: hit.path)
    var isFolder: ObjCBool = false
    // The source can go offline after the last refresh of the roots.
    guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder) else {
      return nil
    }
    return url
  }

  private func start(_ source: Source, confirmedRoot: URL?) {
    let id = source.id
    // The stream keeps only the newest value. A slow main thread cannot collect a queue.
    let (updates, continuation) = AsyncStream.makeStream(
      of: ScanProgress.self, bufferingPolicy: .bufferingNewest(1))
    let (scanner, identifier, dataFolder) = (scanner, identifier, dataFolder)
    // The cancellation of this task goes to the scanner.
    let work = Task.detached(executorPreference: executor) {
      defer { continuation.finish() }
      let root = try confirmedRoot ?? Self.requireRoot(source, identifier)
      let throttle = Throttle(interval: .milliseconds(250))
      return try scanner.scan(source.excluding(dataFolder, under: root), root: root) {
        if throttle.passes() { continuation.yield($0) }
      }
    }
    scans[id] = work
    Task {
      for await value in updates { progress[id] = value }
      do {
        reports[id] = try await work.value
      } catch is CancellationError {
        // The user stopped the scan. This is not an error.
      } catch {
        show(error, "The scan of “\(source.name)” failed")
      }
      await refresh()
      progress[id] = nil
      scans[id] = nil
      // A finished scan can leave preview files that no entry uses.
      await prunePreviewsIfIdle()
    }
  }

  /// Saves the settings of a source. The settings change the next scan only.
  func update(_ source: Source) {
    Task {
      do {
        let registry = registry
        try await background { try registry.update(source) }
      } catch {
        show(error, "Shelfmark cannot save the settings of “\(source.name)”")
      }
      await refresh()
    }
  }

  /// Gives the size of all preview files. It gives nil when the read fails.
  func totalPreviewBytes() async -> Int64? {
    let store = previews
    do {
      return try await background { try store.totalBytes() }
    } catch {
      show(error, "Shelfmark cannot read the preview size")
      return nil
    }
  }

  /// Removes the preview files that no live entry of the catalog uses.
  ///
  /// A running scan writes the keys of its next entries. Thus this runs when no scan
  /// runs. A scan that starts while the prune runs can lose a freshly made preview.
  /// The enricher remakes a lost preview when the next scan reads the file.
  private func prunePreviewsIfIdle() async {
    guard scans.isEmpty, removing.isEmpty else { return }
    do {
      let browser = browser
      let store = previews
      try await background {
        try store.prune(keeping: try browser.previewKeys())
      }
    } catch {
      show(error, "Shelfmark cannot clean up the previews")
    }
  }

  /// Runs work that can block, away from the main thread.
  private func background<Value: Sendable>(
    _ work: @escaping @Sendable () throws -> Value
  ) async throws -> Value {
    try await Task.detached(executorPreference: executor) { try work() }.value
  }

  private nonisolated static func requireRoot(
    _ source: Source, _ identifier: SourceIdentifier
  ) throws -> URL {
    guard let root = identifier.connectedRoot(of: source) else { throw OfflineError() }
    return root
  }

  private static func message(_ error: any Error) -> String {
    switch error {
    case is OfflineError:
      "The source is offline."
    case WalkError.rootUnreadable:
      "The folder cannot be read. The catalog keeps the data of the last scan."
    case SourceIdentifierError.folderNotFound:
      "The folder does not exist."
    case SourceIdentifierError.volumeNotFound:
      "No mounted volume contains the folder."
    default:
      // This text includes the data of database errors.
      String(describing: error)
    }
  }
}

private struct OfflineError: Error {}

/// Runs tasks on Dispatch threads.
///
/// A scan blocks its thread for a long time. It must not use the threads of Swift concurrency.
private final class BlockingExecutor: TaskExecutor {
  private let queue = DispatchQueue(
    label: "dev.shelfmark.app.blocking", qos: .userInitiated, attributes: .concurrent)

  func enqueue(_ job: consuming ExecutorJob) {
    let job = UnownedJob(job)
    queue.async { job.runSynchronously(on: self.asUnownedTaskExecutor()) }
  }
}
