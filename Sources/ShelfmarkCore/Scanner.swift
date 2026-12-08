import Foundation

/// Adds data to a file entry during a scan.
public protocol EntryEnricher: Sendable {
  func enrich(_ entry: inout NewEntry, at url: URL, previous: PreviousFile?, source: Source)
}

/// The totals of a scan that is in progress.
public struct ScanProgress: Sendable {
  public var files, folders: Int
  public var bytes: Int64
  /// The path of the last item, relative to the source root.
  public var currentPath: String
}

/// The result of a finished scan.
public struct ScanReport: Sendable {
  public var files, folders: Int
  public var bytes: Int64
  /// The relative paths of the items that the scan cannot read.
  public var unreadable: [String]
}

/// Reads one source and writes its entries to the catalog.
public struct SourceScanner: Sendable {
  private static let batchSize = 1000

  private let walker: any FileWalker
  private let writer: any ScanWriter
  private let enrichers: [any EntryEnricher]
  /// The store of the preview files. It tells if a stored preview key is still alive.
  private let previewStore: (any PreviewStore)?

  public init(
    walker: any FileWalker, writer: any ScanWriter, enrichers: [any EntryEnricher],
    previewStore: (any PreviewStore)? = nil
  ) {
    self.walker = walker
    self.writer = writer
    self.enrichers = enrichers
    self.previewStore = previewStore
  }

  /// Scans `root` and makes the result the live data of `source`.
  ///
  /// If this function throws, the catalog keeps the data of the last finished scan.
  /// It throws `CancellationError` if the current task is cancelled.
  /// It throws `WalkError.rootUnreadable` if `root` is not the same readable folder at the end.
  public func scan(
    _ source: Source, root: URL, progress: @Sendable (ScanProgress) -> Void
  ) throws -> ScanReport {
    let before = try RootIdentity(root)
    let scanID = try writer.beginScan(sourceID: source.id)
    do {
      let report = try write(source, root: root, scanID: scanID, progress: progress)
      // A disk that disappears during the walk gives an incomplete result.
      guard try RootIdentity(root) == before else { throw WalkError.rootUnreadable }
      // A cancellation can occur after the last item of the walk.
      try Task.checkCancellation()
      try writer.finishScan(scanID)
      return report
    } catch {
      // The caller must get the first error. The catalog removes staged scans when it opens.
      try? writer.discardScan(scanID)
      throw error
    }
  }

  /// Walks the source and adds its entries to the staged scan.
  private func write(
    _ source: Source, root: URL, scanID: Int64, progress: @Sendable (ScanProgress) -> Void
  ) throws -> ScanReport {
    var totals = ScanProgress(files: 0, folders: 0, bytes: 0, currentPath: "")
    var unreadable: [String] = []
    var batch: [NewEntry] = []
    var previous = PreviousFiles(writer: writer, sourceID: source.id)
    try walker.walk(root: root, excludes: source.excludes) { event in
      try Task.checkCancellation()
      switch event {
      case .unreadable(let path):
        unreadable.append(path)
      case .entry(let item):
        var entry = NewEntry(walked: item)
        if !item.isFolder, !item.isSymlink {
          // A read of a dataless file downloads it. Thus the scan uses the stored data.
          if item.isDataless {
            let heals = try keepStoredData(&entry, previous: &previous)
            if heals, !enrichers.isEmpty {
              try enrich(&entry, source: source, root: root, previous: &previous)
            }
          } else if !enrichers.isEmpty {
            try enrich(&entry, source: source, root: root, previous: &previous)
          }
        }
        batch.append(entry)
        if item.isFolder {
          totals.folders += 1
        } else {
          totals.files += 1
          totals.bytes += item.size
        }
        totals.currentPath = item.relativePath
        progress(totals)
        if batch.count == Self.batchSize {
          try writer.append(batch, scanID: scanID)
          batch.removeAll(keepingCapacity: true)
        }
      }
    }
    if !batch.isEmpty {
      try writer.append(batch, scanID: scanID)
    }
    return ScanReport(
      files: totals.files, folders: totals.folders, bytes: totals.bytes, unreadable: unreadable)
  }

  /// Copies the data of the last finished scan to a file that did not change. It gives
  /// true when the enrichers must run again. That is when the stored preview key names
  /// no file in the store. A changed dataless file never goes to the enrichers, because
  /// a read of a dataless file downloads it.
  private func keepStoredData(
    _ entry: inout NewEntry, previous: inout PreviousFiles
  ) throws -> Bool {
    guard let file = try previous.file(entry.walked),
      file.size == entry.walked.size, file.modified == entry.walked.modified
    else { return false }
    entry.fingerprint = file.fingerprint
    entry.previewKey = file.previewKey
    // The fingerprint stays stored. A dead key heals without a read of the file.
    // With no store, the scan cannot check the key. Then it keeps the old behavior.
    guard let store = previewStore, let key = file.previewKey else { return false }
    return !store.contains(key)
  }

  private func enrich(
    _ entry: inout NewEntry, source: Source, root: URL, previous: inout PreviousFiles
  ) throws {
    let file = try previous.file(entry.walked)
    let url = byteExactURL(root.path + "/" + entry.walked.relativePath, isDirectory: false)
    for enricher in enrichers {
      enricher.enrich(&entry, at: url, previous: file, source: source)
    }
  }
}

/// Makes a file URL that has the same bytes as `path`.
///
/// Other URL initializers change the bytes of some names.
func byteExactURL(_ path: String, isDirectory: Bool) -> URL {
  path.withCString {
    URL(fileURLWithFileSystemRepresentation: $0, isDirectory: isDirectory, relativeTo: nil)
  }
}

/// Gets the data of the last finished scan, one folder at a time.
///
/// It keeps only the folders on the path to the current item. This limits the memory use.
private struct PreviousFiles {
  private let writer: any ScanWriter
  private let sourceID: Int64
  /// The paths are bytes. A `String` joins names that are only equivalent.
  private var folders: [(path: Data, files: [Data: PreviousFile])] = []

  init(writer: any ScanWriter, sourceID: Int64) {
    self.writer = writer
    self.sourceID = sourceID
  }

  mutating func file(_ item: WalkedEntry) throws -> PreviousFile? {
    let path = Data(item.relativePath.utf8.dropLast(item.name.utf8.count + 1))
    while let last = folders.last?.path, last != path,
      !(last.isEmpty || path.starts(with: last + Data("/".utf8)))
    {
      folders.removeLast()
    }
    if folders.last?.path != path {
      let files = try writer.previousChildren(
        sourceID: sourceID, folderPath: String(decoding: path, as: UTF8.self))
      folders.append((path, files))
    }
    return folders.last?.files[Data(item.name.utf8)]
  }
}

/// The data that shows if a path is still the same folder on the same volume.
private struct RootIdentity: Equatable {
  private let volume, folder: NSObject

  /// Throws `WalkError.rootUnreadable` if the folder at `root` cannot be read.
  init(_ root: URL) throws {
    // A URL keeps its resource values. Thus this function uses a new URL.
    let url = byteExactURL(root.path, isDirectory: true)
    let values = try? url.resourceValues(forKeys: [
      .volumeIdentifierKey, .fileResourceIdentifierKey,
    ])
    guard let volume = values?.volumeIdentifier as? NSObject,
      let folder = values?.fileResourceIdentifier as? NSObject,
      // A volume that does not respond can still give the identifiers.
      (try? FileManager.default.contentsOfDirectory(atPath: root.path)) != nil
    else { throw WalkError.rootUnreadable }
    self.volume = volume
    self.folder = folder
  }
}
