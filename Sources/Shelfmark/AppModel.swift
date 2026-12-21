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
  /// The sources whose access the app lost on a mounted volume. `refresh`
  /// fills this with the roots. Only these sources offer the reconnect.
  private(set) var grantLost: Set<Int64> = []
  private(set) var progress: [Int64: ScanProgress] = [:]
  /// The results of the scans that finished after the app started.
  private(set) var reports: [Int64: ScanReport] = [:]
  private(set) var removing: Set<Int64> = []
  /// The errors that the user did not see yet.
  private(set) var errors: [String] = []
  var selectedID: Int64?
  var pendingScan: PendingScan?
  var screen: Screen = .browse
  /// A move of the catalog runs, waits, or just succeeded.
  private(set) var moving = false
  /// The move ended. The app shows the quit prompt and closes nothing else.
  private(set) var awaitingRelaunch = false

  private var scans: [Int64: Task<ScanReport, any Error>] = [:]
  private var refreshCount = 0
  /// The number of running cleanups of the preview files. A move waits for zero.
  private var maintenance = 0

  private let registry: any SourceRegistry
  private let browser: any CatalogBrowser
  private let search: any CatalogSearch
  private let duplicates: any DuplicateReader
  private let hasher: any FullHasher
  private let scanner: SourceScanner
  private let identifier: SourceIdentifier
  /// The volumes of this Mac. The move refuses a target on a network volume.
  private let volumes: any VolumeProvider
  /// Opens and ends the security scopes of the granted folders.
  private let scope: SecurityScope
  /// Writes a snapshot of the catalog database.
  private let exporter: any CatalogExporter
  /// Ends the use of the catalog before the app quits.
  private let closer: any CatalogCloser
  /// Remembers the folder of the catalog for the next launch.
  private let saveLocation: @Sendable (URL) -> Void
  /// The store of the preview files.
  let previews: any PreviewStore
  private let dataFolder: URL
  private let executor = BlockingExecutor()

  init(
    registry: any SourceRegistry, browser: any CatalogBrowser, search: any CatalogSearch,
    duplicates: any DuplicateReader, hasher: any FullHasher,
    scanner: SourceScanner, identifier: SourceIdentifier, volumes: any VolumeProvider,
    scope: SecurityScope,
    exporter: any CatalogExporter, closer: any CatalogCloser,
    saveLocation: @escaping @Sendable (URL) -> Void,
    dataFolder: URL, previews: any PreviewStore
  ) {
    self.registry = registry
    self.browser = browser
    self.search = search
    self.duplicates = duplicates
    self.hasher = hasher
    self.scanner = scanner
    self.identifier = identifier
    self.volumes = volumes
    self.scope = scope
    self.exporter = exporter
    self.closer = closer
    self.saveLocation = saveLocation
    self.dataFolder = dataFolder
    self.previews = previews
  }

  var selectedSource: Source? { sources.first { $0.id == selectedID } }

  /// The folder that holds the catalog database and the previews.
  var catalogLocation: URL { dataFolder }

  /// True while work runs that a move or an export must wait for.
  var isBusy: Bool {
    !scans.isEmpty || !removing.isEmpty || maintenance > 0 || moving
  }

  func isScanning(_ id: Int64) -> Bool { scans[id] != nil }

  func canScan(_ id: Int64) -> Bool {
    scans[id] == nil && !removing.contains(id) && sources.contains { $0.id == id } && !moving
  }

  func dismissError() {
    if !errors.isEmpty { errors.removeFirst() }
  }

  func show(_ error: any Error, _ action: String) {
    errors.append("\(action): \(Self.message(error))")
  }

  /// Opens the security scope of a folder or a file that a view picked.
  ///
  /// A pick gives the access grant for one call. The model of the action ends
  /// the scope again: the export and the move end theirs, and a pick that no
  /// action consumed ends its scope at once.
  @discardableResult
  func beginScope(at url: URL, action: String) -> Bool {
    guard scope.start(url) else {
      show(GrantError(), action)
      return false
    }
    return true
  }

  /// Ends one security scope that `beginScope` opened at `url`.
  func endScope(at url: URL) {
    scope.end(url)
  }

  /// Reads the sources again and finds which of them are connected.
  func refresh() async {
    // The catalog is closed after a move. The app only waits for the quit.
    guard !awaitingRelaunch else { return }
    refreshCount += 1
    let current = refreshCount
    do {
      let registry = registry
      let found = try await background { try registry.sources() }
      guard current == refreshCount else { return }
      sources = found
      // The resolution of the source folders runs away from the main thread.
      // It reads the volumes and it mounts nothing.
      let connected = try await background { () -> ([Int64: URL], Set<Int64>) in
        var roots: [Int64: URL] = [:]
        var lost: Set<Int64> = []
        for source in found {
          let state = self.sourceState(of: source)
          roots[source.id] = state.root
          if state.root == nil, state.accessLost { lost.insert(source.id) }
        }
        return (roots, lost)
      }
      guard current == refreshCount else { return }
      (roots, grantLost) = connected
    } catch {
      show(error, "Shelfmark cannot read the catalog")
    }
  }

  /// Adds a source from a folder that the user picked.
  ///
  /// The picker grants the folder for one call. The app keeps the folder open
  /// through its bookmark: `sourceState` opens the access again after every
  /// launch. The scope of the picked folder starts here and stays open for
  /// the session. A folder that the system denies, or one that cannot give a
  /// bookmark, becomes an error instead of a source.
  func addSource(fromImported url: URL) {
    guard refuseBusy("Shelfmark cannot add a source") else { return }
    guard scope.start(url) else {
      show(GrantError(), "Shelfmark cannot add “\(url.lastPathComponent)”")
      return
    }
    Task {
      do {
        let (registry, identifier) = (registry, identifier)
        let added = try await background {
          // The draft is built before the bookmark: the identity does not read it.
          var draft = try identifier.draft(for: url)
          draft.bookmark = try url.bookmarkData(
            options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
          return try registry.addSource(draft)
        }
        await refresh()
        selectedID = added.id
      } catch {
        show(error, "Shelfmark cannot add “\(url.lastPathComponent)”")
      }
    }
  }

  /// Gives the folder of one source and the state of its access. The root is
  /// nil when the source is offline. The access is lost when the volume is
  /// mounted but the app cannot use the folder. Only a lost access makes the
  /// reconnect button appear; a plain offline source is just offline.
  ///
  /// The bookmark wins: the system resolves it to the folder without a
  /// mounted-volume match. The identity match finds the unbookmarked sources,
  /// and the bookmarked sources whose bookmark does not resolve. The scope of
  /// a resolved bookmark starts here and stays open for the session.
  ///
  /// The resolution never mounts a volume. The option `.withoutMounting` ends
  /// the resolve attempt when the volume of the folder is not mounted. An
  /// unplugged disk stays offline, and no scan of the app mounts it again.
  nonisolated func sourceState(of source: Source) -> (root: URL?, accessLost: Bool) {
    if let data = source.bookmark {
      var stale = false
      let url = try? URL(
        resolvingBookmarkData: data, options: [.withSecurityScope, .withoutMounting],
        relativeTo: nil, bookmarkDataIsStale: &stale)
      if let url {
        if scope.start(url) {
          var isFolder: ObjCBool = false
          let exists = FileManager.default.fileExists(atPath: url.path, isDirectory: &isFolder)
          if exists && isFolder.boolValue { return (url, false) }
          // The system resolved a folder that is not there. The grant is no use.
          scope.end(url)
        }
        // The identity match is the fallback of a dead grant. A source
        // without a match keeps the lost access in its state.
        return (identifier.connectedRoot(of: source), true)
      }
      // The volume of the bookmark is not mounted: the source is offline. No
      // pick can change this while the disk is unplugged, so the state carries
      // no lost access.
      return (identifier.connectedRoot(of: source), false)
    }
    return (identifier.connectedRoot(of: source), false)
  }

  /// Tells if a source can get its access from a new pick. Only such a source
  /// shows the reconnect button.
  ///
  /// A source whose access is lost on a mounted volume is a reconnect case. A
  /// source of a build without the sandbox has no bookmark: the scan history
  /// still offers the reconnect of such a source.
  ///
  /// A bookmarked source on an unmounted volume is plain offline. The pill
  /// shows no reconnect while the disk is unplugged.
  ///
  /// The call reads the connected roots and the lost access only. `refresh`
  /// fills both, so no resolution runs here.
  func needsGrant(_ source: Source) -> Bool {
    guard roots[source.id] == nil else { return false }
    if source.bookmark == nil { return source.lastScan != nil }
    return grantLost.contains(source.id)
  }

  /// Replaces the failed bookmark of one source with a new one from a picked folder.
  ///
  /// The picked folder must still match the identity of the source: a pick of a
  /// different volume or subpath shows an error and changes no data. A match
  /// saves the bookmark of the pick and keeps its scope open for the session.
  /// Nothing else changes, and no scan starts.
  func reconnect(_ source: Source, fromImported url: URL) {
    guard refuseBusy("Shelfmark cannot reconnect “\(source.name)”") else { return }
    // The picker grants the folder for this pick. The scope starts here so the
    // identity check can read the folder. A match keeps the scope open for the
    // session: `sourceState` reopens it after each launch.
    guard scope.start(url) else {
      show(GrantError(), "Shelfmark cannot reconnect “\(source.name)”")
      return
    }
    Task {
      do {
        let (registry, identifier) = (registry, identifier)
        try await background {
          // The draft is read only for its identity. The reconnect saves the
          // bookmark alone: the other fields of the source stay as they are.
          guard try identifier.draft(for: url).identity == source.identity else {
            throw ReconnectError(name: source.name)
          }
          let blob = try url.bookmarkData(
            options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil)
          try registry.setBookmark(blob, sourceID: source.id)
        }
      } catch {
        // The grant is a session one only after the bookmark is saved. A failed
        // pick leaves no bookmark: the scope of the pick must not stay open.
        scope.end(url)
        switch error {
        case let mismatch as ReconnectError: show(mismatch, "Shelfmark cannot reconnect")
        default: show(error, "Shelfmark cannot reconnect “\(source.name)”")
        }
      }
      await refresh()
    }
  }

  /// Removes the catalog data of a source. It does not change the files of the source.
  func removeSource(_ source: Source) {
    guard refuseBusy("Shelfmark cannot remove “\(source.name)”") else { return }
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
        let root = try await background { try self.requireRoot(source) }
        pendingScan = PendingScan(source: source, root: root)
      } catch {
        show(error, "Shelfmark cannot scan “\(source.name)”")
      }
    }
  }

  /// Confirms the volume that the user saw and starts the scan.
  ///
  /// The volumes are read again at this step. A disk without UUID has a weak identity,
  /// so the scan starts only when the shown folder still resolves to the shown volume.
  func confirmScan(_ pending: PendingScan) {
    guard canScan(pending.source.id) else { return }
    Task {
      do {
        let (identifier, volumes) = (identifier, volumes)
        let confirmed = try await background {
          identifier.confirmsShownRoot(
            of: pending.source, shownRoot: pending.root, mounted: volumes.mountedVolumes())
        }
        guard confirmed else { throw SourceIdentifierError.volumeChanged }
        start(pending.source, confirmedRoot: pending.root)
      } catch {
        show(error, "Shelfmark cannot scan “\(pending.source.name)”")
      }
    }
  }

  func cancelScan(_ id: Int64) {
    scans[id]?.cancel()
  }

  /// Gives the items of one folder. It gives nil if the catalog cannot be read.
  func children(sourceID: Int64, parentID: Int64?, order: ChildOrder) async -> [Entry]? {
    do {
      let browser = browser
      return try await background {
        try browser.children(sourceID: sourceID, parentID: parentID, order: order)
      }
    } catch {
      show(error, "Shelfmark cannot read the folder")
      return nil
    }
  }

  /// Makes the result that the inspector shows for a selection of the browse screen.
  func browseHit(of source: Source, _ entry: Entry) async -> SearchHit? {
    do {
      let browser = browser
      let path = try await background { try browser.path(of: entry) }
      return SearchHit(entry: entry, sourceName: source.name, path: path)
    } catch {
      show(error, "Shelfmark cannot read the path")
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

  /// Writes a snapshot of the live database to `url`. The reader gets consistent data.
  ///
  /// The scope of the picked file began at the pick. The export is the only
  /// user of the file, so this action ends the scope when the copy is over.
  ///
  /// The file cannot go into the catalog folder: a save with the name of the
  /// database there removes the live database.
  func exportCatalog(to url: URL) {
    guard refuseBusy("Shelfmark cannot export the catalog") else {
      endScope(at: url)
      return
    }
    do {
      try validateExportTarget(url, catalogFolder: dataFolder)
    } catch {
      show(error, "Shelfmark cannot export the catalog")
      endScope(at: url)
      return
    }
    Task {
      do {
        let exporter = exporter
        try await background { try exporter.export(to: url) }
      } catch {
        show(error, "Shelfmark cannot export the catalog")
      }
      endScope(at: url)
    }
  }

  /// Moves the catalog folder to `url`. The app quits after the move.
  ///
  /// The scope of the picked folder began at the pick. The move takes it over
  /// and ends it when the move is over. It gives true in that case, so the
  /// caller can tell a consumed pick from a refused one.
  ///
  /// The move cancels the scans and waits for all work. Then it copies the folder,
  /// checks the copy, records the new location, removes the old files, closes the
  /// catalog, and shows the quit prompt. The location is durable before the removal.
  /// The next launch reads the new location even then.
  @discardableResult
  func moveCatalog(to url: URL) -> Bool {
    guard !moving else {
      endScope(at: url)
      return false
    }
    let inside = url == dataFolder || url.path.hasPrefix(dataFolder.path + "/")
    if inside {
      show(MoveInsideError(), "Shelfmark cannot move the catalog")
      endScope(at: url)
      return false
    }
    guard refuseBusy("Shelfmark cannot move the catalog") else {
      endScope(at: url)
      return false
    }
    moving = true
    Task { await runMove(to: url) }
    return true
  }

  /// Runs the move in the background until the app can quit.
  private func runMove(to url: URL) async {
    do {
      try validateCatalogFolder(url, volumes: volumes)
      // The check runs again: a scan can have started in the last moments.
      guard scans.isEmpty, removing.isEmpty, maintenance == 0 else { throw BusyError() }
      for scan in scans.values { scan.cancel() }
      // New scans cannot start: `moving` is true. Wait for the work that runs now.
      while !scans.isEmpty || !removing.isEmpty || maintenance > 0 {
        try await Task.sleep(for: .milliseconds(100))
      }
      let folder = dataFolder
      let save = saveLocation
      try await background {
        // The location is durable inside the move, before the old folder goes away.
        try ShelfmarkCore.moveCatalog(from: folder, to: url) { save(url) }
      }
      await finishMove()
      // The grant to the new folder stays open to the end of the move: the
      // session rule of the resolved folders. The app quits after this point.
      endScope(at: url)
    } catch is CancellationError {
      moving = false
      endScope(at: url)
    } catch {
      show(error, "Shelfmark cannot move the catalog")
      moving = false
      endScope(at: url)
    }
  }

  /// Ends the move: the copy is in the new place, the location is recorded, and the
  /// old files are gone.
  ///
  /// A failure after the move cannot undo it. The app warns, keeps the new location,
  /// and still shows the quit prompt.
  private func finishMove() async {
    do {
      let closer = closer
      try await background { try closer.close() }
    } catch {
      show(error, "Shelfmark closes the catalog uncleanly")
    }
    awaitingRelaunch = true
  }

  /// Stops a catalog change while a scan, a removal, or a move is running. It shows why.
  private func refuseBusy(_ action: String) -> Bool {
    guard !isBusy else {
      show(BusyError(), action)
      return false
    }
    return true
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

  /// The items that Quick Look shows for the search results.
  ///
  /// `startID` is the selected hit. The list opens there; arrows page through the results.
  func quickLookItems(of hits: [SearchHit], startID: Int64?)
    -> (items: [(item: QuickLookItem, name: String)], start: Int)?
  {
    assemble(hits.map { hit in
      (id: hit.id, sourceID: hit.entry.sourceID, path: hit.path,
       previewKey: hit.entry.previewKey, name: hit.entry.name)
    }, startID: startID)
  }

  /// The items that Quick Look shows for a browse selection and its siblings.
  func quickLookItems(of source: Source, _ entries: [Entry], startID: Int64?) async
    -> (items: [(item: QuickLookItem, name: String)], start: Int)?
  {
    let browser = browser
    var rows: [(id: Int64, sourceID: Int64, path: String, previewKey: String?, name: String)] = []
    for entry in entries {
      // A read error gives the name alone. The panel then still shows a sibling.
      let path = (try? await background { try browser.path(of: entry) }) ?? entry.name
      rows.append(
        (id: entry.id, sourceID: source.id, path: path,
         previewKey: entry.previewKey, name: entry.name))
    }
    return assemble(rows, startID: startID)
  }

  /// Builds the Quick Look list. A row with nothing to show drops out of the list.
  private func assemble(
    _ rows: [(id: Int64, sourceID: Int64, path: String, previewKey: String?, name: String)],
    startID: Int64?
  ) -> (items: [(item: QuickLookItem, name: String)], start: Int)? {
    var items: [(item: QuickLookItem, name: String)] = []
    var start: Int?
    for row in rows {
      guard
        let item = quickLookItem(
          root: roots[row.sourceID], path: row.path, row.previewKey, previews)
      else { continue }
      if row.id == startID { start = items.count }
      items.append((item, row.name))
    }
    guard let start else { return nil }
    return (items, start)
  }

  private func start(_ source: Source, confirmedRoot: URL?) {
    let id = source.id
    // The stream keeps only the newest value. A slow main thread cannot collect a queue.
    let (updates, continuation) = AsyncStream.makeStream(
      of: ScanProgress.self, bufferingPolicy: .bufferingNewest(1))
    let (scanner, dataFolder) = (scanner, dataFolder)
    // The cancellation of this task goes to the scanner.
    let work = Task.detached(executorPreference: executor) {
      defer { continuation.finish() }
      let root = try confirmedRoot ?? self.requireRoot(source)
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
    guard refuseBusy("Shelfmark cannot save the settings of “\(source.name)”") else { return }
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
  /// The enricher remakes a lost preview when the next scan reads the file. A dataless
  /// file keeps its lost preview key until the file is local or changed.
  private func prunePreviewsIfIdle() async {
    guard scans.isEmpty, removing.isEmpty, maintenance == 0, !moving else { return }
    maintenance += 1
    defer { maintenance -= 1 }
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

  /// Gives the folder of a source, or an error when it is offline.
  ///
  /// The call resolves the same way as `refresh`: the bookmark wins, and the
  /// identity match is the fallback.
  private nonisolated func requireRoot(_ source: Source) throws -> URL {
    guard let root = sourceState(of: source).root else { throw OfflineError() }
    return root
  }

  private static func message(_ error: any Error) -> String {
    switch error {
    case is OfflineError:
      "The source is offline."
    case is GrantError:
      "The system did not grant the access to the folder."
    case is BusyError:
      "A scan, a removal, or another catalog change is running. Wait for it to finish."
    case LocationError.notEmpty:
      "The folder is not empty. Shelfmark moves the catalog into an empty folder only."
    case LocationError.networkVolume:
      "The folder is on a network volume. Shelfmark keeps the catalog on this Mac."
    case LocationError.insideCatalog:
      "The export cannot go into the catalog folder. Choose a place outside it."
    case is MoveInsideError:
      "The new folder is inside the old catalog folder. Choose a folder outside it."
    case MoveError.verificationFailed:
      "The copy of the catalog is not identical to the original. The move stopped."
    case WalkError.rootUnreadable:
      "The folder cannot be read. The catalog keeps the data of the last scan."
    case SourceIdentifierError.folderNotFound:
      "The folder does not exist."
    case SourceIdentifierError.volumeNotFound:
      "No mounted volume contains the folder."
    case SourceIdentifierError.volumeChanged:
      "The disk to scan is not the disk that Shelfmark showed. Shelfmark stopped the scan."
    case let mismatch as ReconnectError:
      "This folder is not “\(mismatch.name).”"
    default:
      // This text includes the data of database errors.
      String(describing: error)
    }
  }
}

private struct OfflineError: Error {}

/// The system did not grant the access to a folder.
private struct GrantError: Error {}

/// The picked folder does not match the identity of the stale source.
private struct ReconnectError: Error {
  let name: String
}

/// The app is busy. A scan, a removal, or a catalog change runs.
private struct BusyError: Error {}

/// The new folder of the catalog lies inside the old folder.
private struct MoveInsideError: Error {}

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
