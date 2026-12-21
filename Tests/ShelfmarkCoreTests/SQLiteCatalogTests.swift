import Foundation
import GRDB
import Testing

@testable import ShelfmarkCore

struct SQLiteCatalogTests {
  @Test func browsesTreeWithFolderSizes() throws {
    let (catalog, folder) = try makeCatalog()
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = try catalog.addSource(draft("Disk"))

    let scan = try catalog.beginScan(sourceID: source.id)
    try catalog.append([dir("a"), file("a/b", 3)], scanID: scan)
    // The parent of these entries is in an earlier batch.
    try catalog.append([dir("a/c"), file("a/c/d", 4)], scanID: scan)
    try catalog.finishScan(scan)

    let a = try #require(try catalog.children(sourceID: source.id, parentID: nil, order: .name).first)
    #expect(a.name == "a")
    #expect(a.isFolder)
    #expect(a.size == 7)
    #expect(a.sourceID == source.id)
    let inA = try catalog.children(sourceID: source.id, parentID: a.id, order: .name)
    #expect(inA.map(\.name) == ["b", "c"])
    #expect(inA.map(\.size) == [3, 4])
    #expect(inA.map(\.parentID) == [a.id, a.id])
  }

  @Test func stagedScanIsInvisibleUntilFinished() throws {
    let (catalog, folder) = try makeCatalog()
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = try catalog.addSource(draft("Disk"))
    try scan(catalog, source, [file("old", 1)])

    let next = try catalog.beginScan(sourceID: source.id)
    try catalog.append([file("new", 2)], scanID: next)
    #expect(try rootNames(catalog, source) == ["old"])

    try catalog.finishScan(next)
    #expect(try rootNames(catalog, source) == ["new"])
    #expect(try storedNames(folder) == ["new"])
  }

  @Test func discardKeepsOldData() throws {
    let (catalog, folder) = try makeCatalog()
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = try catalog.addSource(draft("Disk"))
    try scan(catalog, source, [file("old", 1)])

    let next = try catalog.beginScan(sourceID: source.id)
    try catalog.append([file("new", 2)], scanID: next)
    try catalog.discardScan(next)

    #expect(try rootNames(catalog, source) == ["old"])
    #expect(try storedNames(folder) == ["old"])
    #expect(throws: CatalogError.scanNotStaged) { try catalog.finishScan(next) }
    #expect(try rootNames(catalog, source) == ["old"])
  }

  @Test func liveScanCannotBeChangedOrDiscarded() throws {
    let (catalog, folder) = try makeCatalog()
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = try catalog.addSource(draft("Disk"))
    let live = try scan(catalog, source, [file("old", 1)])

    try catalog.discardScan(live)
    #expect(throws: CatalogError.scanNotStaged) {
      try catalog.append([file("new", 2)], scanID: live)
    }
    #expect(throws: CatalogError.scanNotStaged) { try catalog.finishScan(live) }
    #expect(try rootNames(catalog, source) == ["old"])
  }

  @Test func finishKeepsNewerStagedScanOfSameSource() throws {
    let (catalog, folder) = try makeCatalog()
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = try catalog.addSource(draft("Disk"))
    let first = try catalog.beginScan(sourceID: source.id)
    let second = try catalog.beginScan(sourceID: source.id)
    try catalog.append([file("second", 2)], scanID: second)

    try catalog.finishScan(first)
    try catalog.finishScan(second)

    #expect(try rootNames(catalog, source) == ["second"])
  }

  @Test func openingStaleDatabaseDropsUnfinishedScans() throws {
    let folder = try makeTree([:])
    defer { try? FileManager.default.removeItem(at: folder) }
    let databaseURL = folder.appending(path: "catalog.sqlite")
    let source: Source
    let stale: Int64
    do {
      let catalog = try SQLiteCatalog(databaseURL: databaseURL)
      source = try catalog.addSource(draft("Disk"))
      try scan(catalog, source, [file("old", 1)])
      stale = try catalog.beginScan(sourceID: source.id)
      try catalog.append([dir("a"), file("a/new", 2)], scanID: stale)
    }

    let reopened = try SQLiteCatalog(databaseURL: databaseURL)

    #expect(try storedNames(folder) == ["old"])
    #expect(try rootNames(reopened, source) == ["old"])
    #expect(throws: CatalogError.scanNotStaged) { try reopened.finishScan(stale) }
  }

  @Test func previousChildrenReturnsLiveScanFiles() throws {
    let (catalog, folder) = try makeCatalog()
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = try catalog.addSource(draft("Disk"))
    var photo = file("a/photo.jpg", 3)
    photo.fingerprint = Data([1, 2])
    photo.previewKey = "key"
    try scan(catalog, source, [dir("a"), photo, dir("a/sub"), file("top", 1)])
    // A staged scan must not change the result.
    let staged = try catalog.beginScan(sourceID: source.id)
    try catalog.append([dir("a"), file("a/staged", 9)], scanID: staged)

    let inA = try catalog.previousChildren(sourceID: source.id, folderPath: "a")
    #expect(Array(inA.keys) == [key("photo.jpg")])
    #expect(inA[key("photo.jpg")]?.size == 3)
    #expect(inA[key("photo.jpg")]?.modified == nil)
    #expect(inA[key("photo.jpg")]?.fingerprint == Data([1, 2]))
    #expect(inA[key("photo.jpg")]?.previewKey == "key")
    let inRoot = try catalog.previousChildren(sourceID: source.id, folderPath: "")
    #expect(Array(inRoot.keys) == [key("top")])
    #expect(try catalog.previousChildren(sourceID: source.id, folderPath: "none").isEmpty)
    #expect(try catalog.previousChildren(sourceID: source.id + 1, folderPath: "").isEmpty)
  }

  @Test func previousChildrenSeparatesEquivalentFileNames() throws {
    let (catalog, folder) = try makeCatalog()
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = try catalog.addSource(draft("Disk"))
    var composed = file("\u{C9}", 1)
    composed.fingerprint = Data([1])
    composed.previewKey = "composed"
    var decomposed = file("E\u{301}", 2)
    decomposed.fingerprint = Data([2])
    decomposed.previewKey = "decomposed"
    try scan(catalog, source, [composed, decomposed])

    let files = try catalog.previousChildren(sourceID: source.id, folderPath: "")

    #expect(files.count == 2)
    #expect(files[key("\u{C9}")]?.fingerprint == Data([1]))
    #expect(files[key("\u{C9}")]?.previewKey == "composed")
    #expect(files[key("E\u{301}")]?.fingerprint == Data([2]))
    #expect(files[key("E\u{301}")]?.previewKey == "decomposed")
  }

  /// A rescan compares these dates for equality.
  @Test(arguments: [
    315_532_800.000_123_4, 1_000_000_000.000_000_7, 1_765_200_000.123_456_789,
    2_300_000_000.999_999_9,
  ])
  func dateWithSubMillisecondFractionRoundTripsExactly(seconds: Double) throws {
    let (catalog, folder) = try makeCatalog()
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = try catalog.addSource(draft("Disk"))
    let date = Date(timeIntervalSince1970: seconds)
    var entry = file("f", 1)
    entry.walked.created = date
    entry.walked.modified = date
    try scan(catalog, source, [entry])

    let previous = try catalog.previousChildren(sourceID: source.id, folderPath: "")
    #expect(previous[key("f")]?.modified == date)
    let stored = try #require(try catalog.children(sourceID: source.id, parentID: nil, order: .name).first)
    #expect(stored.created == date)
    #expect(stored.modified == date)
  }

  /// `String ==` ignores normalization. Thus these tests compare bytes.
  @Test func keepsNameBytesAndSeparatesEquivalentFolders() throws {
    let (catalog, folder) = try makeCatalog()
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = try catalog.addSource(draft("Disk"))
    let composed = "\u{C9}"
    let decomposed = "E\u{301}"

    let id = try catalog.beginScan(sourceID: source.id)
    try catalog.append([dir(composed), dir(decomposed)], scanID: id)
    try catalog.append(
      [file("\(composed)/one", 1), file("\(decomposed)/two", 2)], scanID: id)
    try catalog.finishScan(id)

    let folders = try catalog.children(sourceID: source.id, parentID: nil, order: .name)
    // The order is the order of the bytes.
    #expect(folders.map { Array($0.name.utf8) } == [Array(decomposed.utf8), Array(composed.utf8)])
    #expect(folders.map(\.size) == [2, 1])
    let inDecomposed = try catalog.previousChildren(sourceID: source.id, folderPath: decomposed)
    #expect(Array(inDecomposed.keys) == [key("two")])
    #expect(
      try nameKeys(folder).prefix(2).map { Array($0.utf8) }
        == Array(
          repeating: Array("\u{E9}".utf8), count: 2))
  }

  /// A combining mark after `/` makes one `Character` with it.
  @Test func findsParentWhenNameStartsWithCombiningMark() throws {
    let (catalog, folder) = try makeCatalog()
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = try catalog.addSource(draft("Disk"))
    let mark = "\u{301}x"
    let id = try catalog.beginScan(sourceID: source.id)
    try catalog.append([dir("a"), dir("a/\(mark)")], scanID: id)
    try catalog.append([file("a/\(mark)/f", 5)], scanID: id)
    try catalog.finishScan(id)

    let a = try #require(try catalog.children(sourceID: source.id, parentID: nil, order: .name).first)
    #expect(a.size == 5)
    #expect(try storedNames(folder).count == 3)
  }

  @Test func storesEntryDetails() throws {
    let (catalog, folder) = try makeCatalog()
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = try catalog.addSource(draft("Disk"))
    var entry = file("IMG.JPG", 3)
    // A file ID can use the top bit, but an SQLite integer has a sign.
    entry.walked.fileID = UInt64.max
    entry.fingerprint = Data([7])
    entry.previewKey = "07"
    try scan(catalog, source, [entry])

    let stored = try #require(try catalog.children(sourceID: source.id, parentID: nil, order: .name).first)
    #expect(stored.ext == "jpg")
    #expect(stored.typeGroup == .image)
    #expect(stored.fileID == UInt64.max)
    #expect(stored.fingerprint == Data([7]))
    #expect(stored.previewKey == "07")
    #expect(stored.created == nil)
  }

  @Test func storesRelativePathsOnly() throws {
    let (catalog, folder) = try makeCatalog()
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = try catalog.addSource(draft("Disk"))
    try scan(catalog, source, [dir("a"), dir("a/b"), file("a/b/c.txt", 1)])

    #expect(try storedNames(folder) == ["a", "b", "c.txt"])
  }

  @Test func removeSourceDeletesItsEntriesOnly() throws {
    let (catalog, folder) = try makeCatalog()
    defer { try? FileManager.default.removeItem(at: folder) }
    let gone = try catalog.addSource(draft("Gone"))
    let kept = try catalog.addSource(draft("Kept"))
    try scan(catalog, gone, [dir("a"), file("a/gone", 1)])
    try scan(catalog, kept, [file("kept", 2)])
    let staged = try catalog.beginScan(sourceID: gone.id)

    try catalog.removeSource(gone.id)

    #expect(try catalog.sources().map(\.id) == [kept.id])
    #expect(try storedNames(folder) == ["kept"])
    #expect(try rootNames(catalog, kept) == ["kept"])
    #expect(throws: CatalogError.scanNotStaged) { try catalog.finishScan(staged) }
  }

  @Test func storesSourcesAndKeepsThemAfterReopen() throws {
    let (catalog, folder) = try makeCatalog()
    defer { try? FileManager.default.removeItem(at: folder) }
    let added = try catalog.addSource(draft("Disk"))
    var changed = added
    changed.kind = .networkShare
    changed.name = "Share"
    changed.identity = .share(address: "smb://host/s", subpath: "p")
    changed.capacity = nil
    changed.freeSpace = 5
    changed.excludes = ["/x", "y"]
    changed.previewsEnabled = false
    #expect(try catalog.sources() == [added])

    try catalog.update(changed)

    let reopened = try SQLiteCatalog(databaseURL: folder.appending(path: "catalog.sqlite"))
    #expect(try reopened.sources() == [changed])
  }

  @Test func skipHiddenPersistsRoundTrip() throws {
    let (catalog, folder) = try makeCatalog()
    defer { try? FileManager.default.removeItem(at: folder) }
    var initial = draft("Disk")
    initial.skipHidden = true
    let added = try catalog.addSource(initial)
    #expect(try catalog.sources() == [added])

    var changed = added
    changed.skipHidden = false
    try catalog.update(changed)

    let reopened = try SQLiteCatalog(databaseURL: folder.appending(path: "catalog.sqlite"))
    #expect(try reopened.sources() == [changed])
  }

  /// The app can hold a `Source` value from before the end of a scan.
  @Test func finishSetsLastScanAndUpdateKeepsIt() throws {
    let (catalog, folder) = try makeCatalog()
    defer { try? FileManager.default.removeItem(at: folder) }
    let before = try catalog.addSource(draft("Disk"))
    let start = Date()
    try scan(catalog, before, [])
    let lastScan = try #require(try catalog.sources().first?.lastScan)
    #expect(lastScan >= start && lastScan <= Date())

    try catalog.update(before)

    #expect(try catalog.sources().first?.lastScan == lastScan)
  }

  @Test func bookmarkRoundTripsThroughAddSourceAndRead() throws {
    let (catalog, folder) = try makeCatalog()
    defer { try? FileManager.default.removeItem(at: folder) }
    var initial = draft("Disk")
    initial.bookmark = Data([1, 2, 3])
    let added = try catalog.addSource(initial)
    #expect(try catalog.sources() == [added])
    #expect(try catalog.bookmark(ofSource: added.id) == Data([1, 2, 3]))

    let reopened = try SQLiteCatalog(databaseURL: folder.appending(path: "catalog.sqlite"))
    #expect(try reopened.sources() == [added])
    #expect(try reopened.bookmark(ofSource: added.id) == Data([1, 2, 3]))

    let plain = try reopened.addSource(draft("Plain"))
    #expect(try reopened.bookmark(ofSource: plain.id) == nil)
    #expect(try reopened.bookmark(ofSource: plain.id + 1) == nil)
  }

  @Test func setBookmarkUpdatesOnlyTheBookmarkColumn() throws {
    let (catalog, folder) = try makeCatalog()
    defer { try? FileManager.default.removeItem(at: folder) }
    let source = try catalog.addSource(draft("Disk"))
    try scan(catalog, source, [file("f", 1)])
    let lastScan = try #require(try catalog.sources().first?.lastScan)

    try catalog.setBookmark(Data([9]), sourceID: source.id)
    #expect(try catalog.bookmark(ofSource: source.id) == Data([9]))
    #expect(try catalog.sources().first?.lastScan == lastScan)
    #expect(try rootNames(catalog, source) == ["f"])

    try catalog.setBookmark(nil, sourceID: source.id)
    #expect(try catalog.bookmark(ofSource: source.id) == nil)
    #expect(try catalog.sources().first?.lastScan == lastScan)
  }

  @Test func updateCarriesTheBookmark() throws {
    let (catalog, folder) = try makeCatalog()
    defer { try? FileManager.default.removeItem(at: folder) }
    var initial = draft("Disk")
    initial.bookmark = Data([5])
    var source = try catalog.addSource(initial)
    #expect(try catalog.bookmark(ofSource: source.id) == Data([5]))

    source.name = "Renamed"
    try catalog.update(source)
    #expect(try catalog.bookmark(ofSource: source.id) == Data([5]))

    source.name = "Renamed again"
    try catalog.update(source)
    #expect(try catalog.sources() == [source])

    var without = source
    without.bookmark = nil
    try catalog.update(without)
    #expect(try catalog.bookmark(ofSource: source.id) == nil)
  }

  // MARK: - Helpers

  private func key(_ name: String) -> Data {
    Data(name.utf8)
  }

  private func nameKeys(_ folder: URL) throws -> [String] {
    let database = try DatabaseQueue(path: folder.appending(path: "catalog.sqlite").path)
    return try database.read {
      try String.fetchAll($0, sql: "SELECT nameKey FROM entry ORDER BY id")
    }
  }

  /// Does a full scan that finds `entries`.
  @discardableResult
  private func scan(_ catalog: SQLiteCatalog, _ source: Source, _ entries: [NewEntry]) throws
    -> Int64
  {
    let id = try catalog.beginScan(sourceID: source.id)
    try catalog.append(entries, scanID: id)
    try catalog.finishScan(id)
    return id
  }

  private func rootNames(_ catalog: SQLiteCatalog, _ source: Source) throws -> [String] {
    try catalog.children(sourceID: source.id, parentID: nil, order: .name).map(\.name)
  }

  /// Reads all stored names. This includes rows that the catalog API does not show.
  private func storedNames(_ folder: URL) throws -> [String] {
    let database = try DatabaseQueue(path: folder.appending(path: "catalog.sqlite").path)
    return try database.read {
      try String.fetchAll($0, sql: "SELECT name FROM entry ORDER BY name")
    }
  }

  private func makeCatalog() throws -> (SQLiteCatalog, URL) {
    let folder = try makeTree([:])
    return (try SQLiteCatalog(databaseURL: folder.appending(path: "catalog.sqlite")), folder)
  }

  private func draft(_ name: String) -> SourceDraft {
    SourceDraft(
      kind: .disk, name: name, identity: .volume(uuid: "U-\(name)", subpath: ""),
      capacity: 1000, freeSpace: 400, excludes: ["Caches"], previewsEnabled: true)
  }

  private func dir(_ path: String) -> NewEntry {
    NewEntry(walked: WalkedEntry(relativePath: path, name: lastName(path), isFolder: true))
  }

  private func file(_ path: String, _ size: Int64) -> NewEntry {
    NewEntry(walked: WalkedEntry(relativePath: path, name: lastName(path), size: size))
  }

  /// Splits the bytes, because `Character` rules can join `/` to a combining mark.
  private func lastName(_ path: String) -> String {
    String(decoding: path.utf8.split(separator: UInt8(ascii: "/")).last!, as: UTF8.self)
  }
}
