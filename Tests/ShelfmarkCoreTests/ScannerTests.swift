import Foundation
import GRDB
import Synchronization
import Testing

@testable import ShelfmarkCore

struct ScannerTests {
  @Test func writesAllEntriesAndReportsTotals() throws {
    let world = try World(excludes: ["Caches"])
    defer { world.remove() }
    let excludes = Mutex<[String]>([])
    let walker = FakeWalker { _, given, _, visit in
      excludes.withLock { $0 = given }
      try visit(dir("a"))
      try visit(file("a/b", 3))
      try visit(.unreadable("a/locked"))
      try visit(file("c", 4))
    }
    let seen = Mutex<[ScanProgress]>([])

    let report = try world.scan(walker) { update in seen.withLock { $0.append(update) } }

    #expect(report.files == 2)
    #expect(report.folders == 1)
    #expect(report.bytes == 7)
    #expect(report.unreadable == ["a/locked"])
    #expect(excludes.withLock { $0 } == ["Caches"])
    let updates = seen.withLock { $0 }
    #expect(updates.map(\.currentPath) == ["a", "a/b", "c"])
    #expect(updates.last?.files == 2)
    #expect(updates.last?.folders == 1)
    #expect(updates.last?.bytes == 7)
    #expect(try world.rootNames() == ["a", "c"])
    let a = try #require(try world.catalog.children(sourceID: world.source.id, parentID: nil, order: .name).first)
    #expect(a.size == 3)
  }

  /// The scan passes the stored switch of the source to the walker.
  @Test func scannerPassesSkipHiddenToTheWalker() throws {
    let world = try World(excludes: [])
    defer { world.remove() }
    let captured = Mutex<Bool?>(nil)
    let walker = FakeWalker { _, _, skipHidden, _ in
      captured.withLock { $0 = skipHidden }
    }

    try world.scan(walker, skipHidden: true)
    #expect(captured.withLock { $0 } == true)

    try world.scan(walker)
    #expect(captured.withLock { $0 } == false)
  }

  /// The rescan deletes the rows of a dot folder that `skipHidden` prunes, and the
  /// other behavior of the scan does not change.
  @Test func rescanWithSkipHiddenRemovesDotFoldersOnly() throws {
    let world = try World(excludes: [])
    defer { world.remove() }
    try world.scan(
      FakeWalker { _, _, skipHidden, visit in
        #expect(!skipHidden)
        try visit(file("top", 1))
        try visit(dir(".dot"))
        try visit(file(".dot/hidden", 2))
        try visit(dir("a"))
        try visit(file("a/kept", 3))
      },
      enrichers: [FingerprintStub(), PreviewKeyStub()])

    var hidden = world.source
    hidden.skipHidden = true
    // The scan takes the flag from the caller, not from the saved row. Persistence is
    // covered by the round-trip test in SQLiteCatalogTests.
    try world.catalog.update(hidden)

    let report = try world.scan(
      FakeWalker { _, _, skipHidden, visit in
        #expect(skipHidden)
        try visit(file("top", 1))
        try visit(dir("a"))
        try visit(.unreadable("a"))
      },
      skipHidden: true,
      enrichers: [FingerprintStub(), PreviewKeyStub()])

    #expect(report.files == 1)
    #expect(report.folders == 1)
    #expect(report.bytes == 1)
    #expect(report.unreadable == ["a"])
    #expect(try world.rootNames() == ["a", "top"])
    let root = try world.catalog.children(sourceID: world.source.id, parentID: nil, order: .name)
    #expect(root.first { $0.name == "top" }?.size == 1)
    let a = try #require(root.first { $0.name == "a" })
    // The carry-over of the unreadable folder keeps the stored data of the old rows.
    let kept = try world.catalog.children(sourceID: world.source.id, parentID: a.id, order: .name)
    #expect(kept.map(\.name) == ["kept"])
    #expect(kept.first?.size == 3)
    #expect(kept.first?.fingerprint == Data([9]))
    #expect(kept.first?.previewKey == "key-1")
    #expect(a.size == 3)
    // No row of the dot subtree stays.
    #expect(try allEntryNames(world.folder) == ["a", "kept", "top"])
  }

  @Test func writesInBatchesOf1000() throws {
    let world = try World()
    defer { world.remove() }
    let writer = RecordingWriter(world.catalog)
    let walker = FakeWalker { _, _, _, visit in
      for index in 0..<2001 { try visit(file("f\(index)", 1)) }
    }

    try world.scan(walker, writer: writer)

    #expect(writer.batches == [1000, 1000, 1])
    #expect(try world.rootNames().count == 2001)
  }

  @Test func cancelledScanKeepsOldData() async throws {
    let world = try World()
    defer { world.remove() }
    try world.scanOldData()
    let writer = RecordingWriter(world.catalog)
    let visited = Mutex(0)
    let walker = FakeWalker { _, _, _, visit in
      for index in 0..<2000 {
        if index == 1500 { withUnsafeCurrentTask { $0?.cancel() } }
        try visit(file("new\(index)", 1))
        visited.withLock { $0 += 1 }
      }
    }

    let task = Task { try world.scan(walker, writer: writer) }

    await #expect(throws: CancellationError.self) { try await task.value }
    // The scan stops at the first item after the cancellation.
    #expect(visited.withLock { $0 } == 1500)
    let discarded = try #require(writer.discarded.first)
    #expect(throws: CatalogError.scanNotStaged) { try world.catalog.finishScan(discarded) }
    #expect(try world.rootNames() == ["old"])
  }

  /// There is no subsequent item that can see this cancellation.
  @Test func cancellationAtLastEntryKeepsOldData() async throws {
    let world = try World()
    defer { world.remove() }
    try world.scanOldData()
    let walker = FakeWalker { _, _, _, visit in
      try visit(file("new", 1))
      withUnsafeCurrentTask { $0?.cancel() }
    }

    let task = Task { try world.scan(walker) }

    await #expect(throws: CancellationError.self) { try await task.value }
    #expect(try world.rootNames() == ["old"])
  }

  @Test func failingWalkKeepsOldData() throws {
    let world = try World()
    defer { world.remove() }
    try world.scanOldData()
    let writer = RecordingWriter(world.catalog)
    let walker = FakeWalker { _, _, _, visit in
      for index in 0..<1001 { try visit(file("new\(index)", 1)) }
      throw Broken()
    }

    #expect(throws: Broken.self) { try world.scan(walker, writer: writer) }

    #expect(writer.discarded.count == 1)
    #expect(try world.rootNames() == ["old"])
  }

  @Test func rootRemovedDuringWalkKeepsOldData() throws {
    let world = try World()
    defer { world.remove() }
    try world.scanOldData()
    let walker = FakeWalker { root, _, _, visit in
      try FileManager.default.removeItem(at: root)
      try visit(.unreadable("old"))
    }

    #expect(throws: WalkError.rootUnreadable) { try world.scan(walker) }

    #expect(try world.rootNames() == ["old"])
  }

  /// A different disk can appear at the same path during a walk.
  @Test func rootReplacedDuringWalkKeepsOldData() throws {
    let world = try World()
    defer { world.remove() }
    try world.scanOldData()
    let walker = FakeWalker { root, _, _, _ in
      let files = FileManager.default
      // The old folder stays, thus the new folder cannot get its file ID.
      try files.moveItem(at: root, to: root.deletingLastPathComponent().appending(path: "gone"))
      try files.createDirectory(at: root, withIntermediateDirectories: false)
    }

    #expect(throws: WalkError.rootUnreadable) { try world.scan(walker) }

    #expect(try world.rootNames() == ["old"])
  }

  @Test func rootThatCannotBeListedAfterWalkKeepsOldData() throws {
    let world = try World()
    defer { world.remove() }
    try world.scanOldData()
    let walker = FakeWalker { root, _, _, _ in
      try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: root.path)
    }
    defer {
      try? FileManager.default.setAttributes(
        [.posixPermissions: 0o755], ofItemAtPath: world.root.path)
    }

    #expect(throws: WalkError.rootUnreadable) { try world.scan(walker) }

    #expect(try world.rootNames() == ["old"])
  }

  @Test func missingRootKeepsOldData() throws {
    let world = try World()
    defer { world.remove() }
    try world.scanOldData()
    try FileManager.default.removeItem(at: world.root)

    #expect(throws: WalkError.rootUnreadable) { try world.scan(FakeWalker { _, _, _, _ in }) }

    #expect(try world.rootNames() == ["old"])
  }

  @Test func skipsEnrichersForDatalessAndSymlinks() throws {
    let world = try World()
    defer { world.remove() }
    let spy = SpyEnricher()
    let walker = FakeWalker { _, _, _, visit in
      try visit(dir("a"))
      try visit(file("link", 1, symlink: true))
      try visit(file("cloud", 2, dataless: true))
      try visit(file("a/plain", 3))
    }

    try world.scan(walker, enrichers: [spy])

    #expect(spy.calls.map(\.path) == ["a/plain"])
    #expect(spy.calls.first?.source == world.source)
  }

  /// The cloud provider can remove the contents of a file. The stored data must stay.
  @Test(arguments: [true, false])
  func keepsDataOfUnchangedDatalessFile(hasEnrichers: Bool) throws {
    let world = try World()
    defer { world.remove() }
    try world.scanEnrichedFile()
    let spy = SpyEnricher()

    try world.scan(
      FakeWalker { _, _, _, visit in
        try visit(file("f", 1, dataless: true, modified: firstDate))
      },
      enrichers: hasEnrichers ? [spy] : [])

    let stored = try world.firstEntry()
    #expect(stored.fingerprint == Data([9]))
    #expect(stored.previewKey == "key-1")
    #expect(spy.calls.isEmpty)
  }

  @Test(arguments: [(Int64(2), firstDate), (Int64(1), firstDate + 1)])
  func dropsDataOfChangedDatalessFile(size: Int64, modified: Date) throws {
    let world = try World()
    defer { world.remove() }
    try world.scanEnrichedFile()

    try world.scan(
      FakeWalker { _, _, _, visit in
        try visit(file("f", size, dataless: true, modified: modified))
      })

    let stored = try world.firstEntry()
    #expect(stored.fingerprint == nil)
    #expect(stored.previewKey == nil)
  }

  /// A subsequent enricher can use the data of an earlier one.
  @Test func appliesEnrichersInOrderAndStoresResult() throws {
    let world = try World()
    defer { world.remove() }

    try world.scan(
      FakeWalker { _, _, _, visit in try visit(file("f", 1)) },
      enrichers: [FingerprintStub(), PreviewKeyStub()])

    let stored = try #require(
      try world.catalog.children(sourceID: world.source.id, parentID: nil, order: .name).first)
    #expect(stored.fingerprint == Data([9]))
    #expect(stored.previewKey == "key-1")
  }

  @Test func passesPreviousFileToEnrichers() throws {
    let world = try World()
    defer { world.remove() }
    // The sizes identify the files. The two folder names are equivalent, but not equal.
    let first = FakeWalker { _, _, _, visit in
      try visit(dir("\u{C9}"))
      try visit(file("\u{C9}/f", 1))
      try visit(dir("E\u{301}"))
      try visit(file("E\u{301}/f", 2))
      try visit(file("top", 3))
    }
    try world.scan(first)
    let spy = SpyEnricher()
    // The walk goes into a folder and then comes back to its parent.
    let second = FakeWalker { _, _, _, visit in
      try visit(dir("\u{C9}"))
      try visit(file("\u{C9}/f", 10))
      try visit(file("\u{C9}/new", 10))
      try visit(dir("E\u{301}"))
      try visit(file("E\u{301}/f", 10))
      try visit(file("top", 10))
    }

    try world.scan(second, enrichers: [spy])

    #expect(spy.calls.map(\.previousSize) == [1, nil, 2, 3])
  }

  @Test func readsPreviousDataOneTimeForEachFolder() throws {
    let world = try World()
    defer { world.remove() }
    let writer = RecordingWriter(world.catalog)
    let walker = FakeWalker { _, _, _, visit in
      try visit(file("one", 1))
      try visit(dir("a"))
      try visit(file("a/two", 1))
      try visit(file("a/three", 1))
      try visit(file("four", 1))
    }

    try world.scan(walker, writer: writer, enrichers: [SpyEnricher()])

    #expect(writer.folderReads == ["", "a"])
  }

  /// `String ==` ignores normalization. Thus this test compares bytes.
  @Test(arguments: ["\u{C9}", "E\u{301}", "a #?%"])
  func givesEnrichersTheNameBytes(name: String) throws {
    let world = try World()
    defer { world.remove() }
    let spy = SpyEnricher()

    try world.scan(
      FakeWalker { _, _, _, visit in try visit(file(name, 1)) }, enrichers: [spy])

    let call = try #require(spy.calls.first)
    #expect(Array(call.urlPath.utf8) == Array((world.root.path + "/" + name).utf8))
  }

  /// Artur's decision 2026-12-09: a permission lapse in a rescan keeps the rows of the
  /// last readable scan of that subfolder. The report still lists the unreadable path.
  @Test func rescanKeepsTheRowsOfAnUnreadableSubfolder() throws {
    let world = try World()
    defer { world.remove() }
    try world.scan(
      FakeWalker { _, _, _, visit in
        try visit(dir("a"))
        try visit(dir("a/locked"))
        try visit(file("a/locked/gone", 5))
        try visit(file("a/fresh", 1))
      },
      enrichers: [FingerprintStub(), PreviewKeyStub()])
    let before = try #require(
      try world.catalog.previousChildren(
        sourceID: world.source.id, folderPath: "a/locked")[Data("gone".utf8)])

    let report = try world.scan(
      FakeWalker { _, _, _, visit in
        try visit(dir("a"))
        try visit(dir("a/locked"))
        try visit(.unreadable("a/locked"))
        try visit(file("a/fresh", 1))
      },
      enrichers: [FingerprintStub(), PreviewKeyStub()])

    #expect(report.unreadable == ["a/locked"])
    let a = try #require(try world.catalog.children(sourceID: world.source.id, parentID: nil, order: .name).first)
    let locked = try #require(try world.catalog.children(sourceID: world.source.id, parentID: a.id, order: .name)
      .first { $0.name == "locked" })
    let kept = try world.catalog.children(sourceID: world.source.id, parentID: locked.id, order: .name)
    #expect(kept.map(\.name) == ["gone"])
    #expect(kept.first?.size == 5)
    #expect(kept.first?.fingerprint == Data([9]))
    #expect(kept.first?.previewKey == "key-1")
    #expect(a.size == 6)
    // The carried row answers the reuse questions of the next scan.
    let carried = try #require(
      try world.catalog.previousChildren(
        sourceID: world.source.id, folderPath: "a/locked")[Data("gone".utf8)])
    #expect(carried.fingerprint == before.fingerprint)
    #expect(carried.previewKey == before.previewKey)
  }

  /// A first scan has no old rows. The unreadable subfolder stays empty in the catalog.
  @Test func firstScanWithAnUnreadableSubfolderKeepsNothing() throws {
    let world = try World()
    defer { world.remove() }

    let report = try world.scan(
      FakeWalker { _, _, _, visit in
        try visit(dir("a"))
        try visit(dir("a/locked"))
        try visit(.unreadable("a/locked"))
      })

    #expect(report.unreadable == ["a/locked"])
    let a = try #require(try world.catalog.children(sourceID: world.source.id, parentID: nil, order: .name).first)
    let locked = try #require(try world.catalog.children(sourceID: world.source.id, parentID: a.id, order: .name)
      .first)
    #expect(try world.catalog.children(sourceID: world.source.id, parentID: locked.id, order: .name).map(\.name)
      == [])
  }

  /// A folder that the rescan does not visit at all is a deletion, not a permission lapse.
  @Test func rescanWithoutTheSubfolderDeletesItsRows() throws {
    let world = try World()
    defer { world.remove() }
    try world.scan(
      FakeWalker { _, _, _, visit in
        try visit(dir("a"))
        try visit(dir("a/locked"))
        try visit(file("a/locked/gone", 5))
        try visit(file("a/fresh", 1))
      })

    try world.scan(
      FakeWalker { _, _, _, visit in
        try visit(dir("a"))
        try visit(file("a/fresh", 1))
      })

    let a = try #require(try world.catalog.children(sourceID: world.source.id, parentID: nil, order: .name).first)
    #expect(
      try world.catalog.children(sourceID: world.source.id, parentID: a.id, order: .name).map(\.name)
        == ["fresh"])
  }

  @Test func rescanKeepsDataOfOtherSources() throws {
    let world = try World()
    defer { world.remove() }
    try world.scanOldData()
    let other = try world.catalog.addSource(
      SourceDraft(kind: .folder, name: "Other", identity: .volume(uuid: "V", subpath: "")))
    let live = try world.catalog.beginScan(sourceID: other.id)
    try world.catalog.append(
      [NewEntry(walked: WalkedEntry(relativePath: "kept", name: "kept"))], scanID: live)
    try world.catalog.finishScan(live)
    // This scan is older than the rescan, as when two sources scan at one time.
    let staged = try world.catalog.beginScan(sourceID: other.id)
    try world.catalog.append(
      [NewEntry(walked: WalkedEntry(relativePath: "next", name: "next"))], scanID: staged)

    try world.scan(FakeWalker { _, _, _, visit in try visit(file("new", 1)) })

    #expect(try world.rootNames() == ["new"])
    #expect(try world.catalog.children(sourceID: other.id, parentID: nil, order: .name).map(\.name) == ["kept"])
    try world.catalog.finishScan(staged)
    #expect(try world.catalog.children(sourceID: other.id, parentID: nil, order: .name).map(\.name) == ["next"])
  }
}

// MARK: - Helpers

private let firstDate = Date(timeIntervalSince1970: 1_765_200_000.123_456_789)

private func dir(_ path: String) -> WalkEvent {
  .entry(WalkedEntry(relativePath: path, name: lastName(path), isFolder: true))
}

private func file(
  _ path: String, _ size: Int64, symlink: Bool = false, dataless: Bool = false,
  modified: Date? = nil
) -> WalkEvent {
  .entry(
    WalkedEntry(
      relativePath: path, name: lastName(path), isSymlink: symlink, isDataless: dataless,
      size: size, modified: modified))
}

/// Splits the bytes, because `Character` rules can join `/` to a combining mark.
private func lastName(_ path: String) -> String {
  String(decoding: path.utf8.split(separator: UInt8(ascii: "/")).last!, as: UTF8.self)
}

/// Gives the names of every stored entry row, read from the database file.
private func allEntryNames(_ folder: URL) throws -> [String] {
  let database = try DatabaseQueue(path: folder.appending(path: "catalog.sqlite").path)
  return try database.read {
    try String.fetchAll($0, sql: "SELECT name FROM entry ORDER BY name")
  }
}

private struct Broken: Error {}

private struct FakeWalker: FileWalker {
  typealias Visit = (WalkEvent) throws -> Void
  let body: @Sendable (URL, [String], Bool, Visit) throws -> Void

  init(_ body: @escaping @Sendable (URL, [String], Bool, Visit) throws -> Void) {
    self.body = body
  }

  func walk(root: URL, excludes: [String], skipHidden: Bool, visit: Visit) throws {
    try body(root, excludes, skipHidden, visit)
  }
}

/// A real catalog with one source and a real root folder.
private struct World {
  let folder, root: URL
  let catalog: SQLiteCatalog
  let source: Source

  init(excludes: [String] = []) throws {
    folder = try makeTree(["root/": 0])
    root = folder.appending(path: "root")
    catalog = try SQLiteCatalog(databaseURL: folder.appending(path: "catalog.sqlite"))
    source = try catalog.addSource(
      SourceDraft(
        kind: .folder, name: "Disk", identity: .volume(uuid: "U", subpath: ""),
        excludes: excludes))
  }

  @discardableResult
  func scan(
    _ walker: FakeWalker, skipHidden: Bool = false, writer: (any ScanWriter)? = nil,
    enrichers: [any EntryEnricher] = [],
    progress: @Sendable (ScanProgress) -> Void = { _ in }
  ) throws -> ScanReport {
    var source = self.source
    source.skipHidden = skipHidden
    return try SourceScanner(walker: walker, writer: writer ?? catalog, enrichers: enrichers)
      .scan(source, root: root, progress: progress)
  }

  /// Finishes a scan that finds one file with the name `old`.
  func scanOldData() throws {
    try scan(FakeWalker { _, _, _, visit in try visit(file("old", 1)) })
  }

  /// Finishes a scan that stores a fingerprint and a preview key for the file `f`.
  func scanEnrichedFile() throws {
    try scan(
      FakeWalker { _, _, _, visit in try visit(file("f", 1, modified: firstDate)) },
      enrichers: [FingerprintStub(), PreviewKeyStub()])
  }

  func firstEntry() throws -> Entry {
    try #require(try catalog.children(sourceID: source.id, parentID: nil, order: .name).first)
  }

  func rootNames() throws -> [String] {
    try catalog.children(sourceID: source.id, parentID: nil, order: .name).map(\.name)
  }

  func remove() {
    try? FileManager.default.removeItem(at: folder)
  }
}

private struct EnrichCall {
  var path, urlPath: String
  var previousSize: Int64?
  var source: Source
}

private final class SpyEnricher: EntryEnricher {
  private let log = Mutex<[EnrichCall]>([])

  var calls: [EnrichCall] { log.withLock { $0 } }

  func enrich(_ entry: inout NewEntry, at url: URL, previous: PreviousFile?, source: Source) {
    let call = EnrichCall(
      path: entry.walked.relativePath, urlPath: url.path, previousSize: previous?.size,
      source: source)
    log.withLock { $0.append(call) }
  }
}

private struct FingerprintStub: EntryEnricher {
  func enrich(_ entry: inout NewEntry, at url: URL, previous: PreviousFile?, source: Source) {
    entry.fingerprint = Data([9])
  }
}

private struct PreviewKeyStub: EntryEnricher {
  func enrich(_ entry: inout NewEntry, at url: URL, previous: PreviousFile?, source: Source) {
    entry.previewKey = entry.fingerprint.map { "key-\($0.count)" }
  }
}

/// Records the calls and sends them to a real writer.
private final class RecordingWriter: ScanWriter {
  private let inner: any ScanWriter
  private let log = Mutex<(batches: [Int], discarded: [Int64], folderReads: [String])>(
    ([], [], []))

  init(_ inner: any ScanWriter) {
    self.inner = inner
  }

  var batches: [Int] { log.withLock { $0.batches } }
  var discarded: [Int64] { log.withLock { $0.discarded } }
  var folderReads: [String] { log.withLock { $0.folderReads } }

  func beginScan(sourceID: Int64) throws -> Int64 {
    try inner.beginScan(sourceID: sourceID)
  }

  func append(_ entries: [NewEntry], scanID: Int64) throws {
    log.withLock { $0.batches.append(entries.count) }
    try inner.append(entries, scanID: scanID)
  }

  func finishScan(_ scanID: Int64) throws {
    try inner.finishScan(scanID)
  }

  func discardScan(_ scanID: Int64) throws {
    log.withLock { $0.discarded.append(scanID) }
    try inner.discardScan(scanID)
  }

  func markUnreadable(_ paths: [String], scanID: Int64) throws {
    try inner.markUnreadable(paths, scanID: scanID)
  }

  func previousChildren(sourceID: Int64, folderPath: String) throws -> [Data: PreviousFile] {
    log.withLock { $0.folderReads.append(folderPath) }
    return try inner.previousChildren(sourceID: sourceID, folderPath: folderPath)
  }
}
