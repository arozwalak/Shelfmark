import Foundation
import GRDB
import Testing

@testable import ShelfmarkCore

private struct FakeVolumes: VolumeProvider {
  var volumes: [VolumeInfo]
  func mountedVolumes() -> [VolumeInfo] { volumes }
}

/// One volume for the tests. The tests read the local flag only.
private func volume(of root: URL, isLocal: Bool) -> VolumeInfo {
  VolumeInfo(
    root: root, uuid: nil, name: root.lastPathComponent, capacity: 1000, freeSpace: 500,
    isLocal: isLocal, remountURL: nil)
}

struct CatalogLocationTests {
  @Test func refusesNetworkVolume() throws {
    let root = try makeTree(["target/": 0])
    defer { try? FileManager.default.removeItem(at: root) }
    // A deeper network volume wins over the local startup disk that contains it.
    let volumes = FakeVolumes(volumes: [
      volume(of: URL(fileURLWithPath: "/"), isLocal: true),
      volume(of: root, isLocal: false),
    ])

    #expect(throws: LocationError.networkVolume) {
      try validateCatalogFolder(root.appending(path: "target"), volumes: volumes)
    }
  }

  @Test func refusesNonEmptyFolder() throws {
    let root = try makeTree(["target/": 0, "target/data.sqlite": 0, "target/.DS_Store": 0])
    defer { try? FileManager.default.removeItem(at: root) }
    let volumes = FakeVolumes(volumes: [volume(of: URL(fileURLWithPath: "/"), isLocal: true)])

    // An invisible file such as `.DS_Store` is content too.
    #expect(throws: LocationError.notEmpty) {
      try validateCatalogFolder(root.appending(path: "target"), volumes: volumes)
    }
  }

  @Test func acceptsEmptyLocalFolder() throws {
    let root = try makeTree(["target/": 0])
    defer { try? FileManager.default.removeItem(at: root) }
    let volumes = FakeVolumes(volumes: [volume(of: URL(fileURLWithPath: "/"), isLocal: true)])

    try validateCatalogFolder(root.appending(path: "target"), volumes: volumes)
  }

  @Test func exportRefusesTheCatalogFolderAndEverythingInsideIt() throws {
    let folder = try makeTree(["previews/": 0])
    defer { try? FileManager.default.removeItem(at: folder) }
    let files = FileManager.default

    // The database file of the catalog, a subfolder, and a link to the folder.
    let database = folder.appending(path: "catalog.sqlite")
    let inside = folder.appending(path: "previews")
    let link = files.temporaryDirectory.appending(path: "shelfmark-link-\(UUID().uuidString)")
    try files.createSymbolicLink(at: link, withDestinationURL: folder)
    defer { try? files.removeItem(at: link) }

    for url in [database, inside, link] {
      #expect(throws: LocationError.insideCatalog) {
        try validateExportTarget(url, catalogFolder: folder)
      }
    }
    // A place outside the catalog folder is good.
    try validateExportTarget(
      files.temporaryDirectory.appending(path: "export-\(UUID().uuidString).sqlite"),
      catalogFolder: folder)
  }

  @Test func moveKeepsDatabaseAndPreviews() throws {
    let files = FileManager.default
    let from = try makeTree(["previews/ab/s1.png": 8, "previews/ab/s2.png": 12])
    defer { try? files.removeItem(at: from) }
    let catalog = try SQLiteCatalog(databaseURL: from.appending(path: "catalog.sqlite"))
    let source = try catalog.addSource(draft("Disk"))
    let scanID = try catalog.beginScan(sourceID: source.id)
    try catalog.append([dir("a"), file("a/f.txt", 5)], scanID: scanID)
    try catalog.finishScan(scanID)

    let to = try makeTree([:])
    defer { try? files.removeItem(at: to) }

    try moveCatalog(from: from, to: to)

    // The old folder and the files in it are gone.
    #expect(!files.fileExists(atPath: from.path))
    // The database opens at the new place and keeps the data.
    let moved = try SQLiteCatalog(databaseURL: to.appending(path: "catalog.sqlite"))
    #expect(try moved.sources().map(\.id) == [source.id])
    let a = try #require(try moved.children(sourceID: source.id, parentID: nil, order: .name).first)
    #expect(a.name == "a")
    #expect(a.isFolder)
    #expect(a.size == 5)
    #expect(try moved.children(sourceID: source.id, parentID: a.id, order: .name).map(\.name) == ["f.txt"])
    // The previews are exact copies of the files that `makeTree` wrote.
    #expect(try Data(contentsOf: to.appending(path: "previews/ab/s1.png")) == Data(count: 8))
    #expect(try Data(contentsOf: to.appending(path: "previews/ab/s2.png")) == Data(count: 12))
  }

  /// The next launch reads the location that the move persisted. The location is
  /// durable before the old folder goes away, so a crash cannot make the app point
  /// at a path that no longer holds a catalog.
  @Test func movePersistsTheLocationBeforeItRemovesTheOldFolder() throws {
    let files = FileManager.default
    let from = try makeTree(["previews/k/old.png": 6])
    defer { try? files.removeItem(at: from) }
    let catalog = try SQLiteCatalog(databaseURL: from.appending(path: "catalog.sqlite"))
    let source = try catalog.addSource(draft("Disk"))
    let scanID = try catalog.beginScan(sourceID: source.id)
    try catalog.append([file("f.txt", 3)], scanID: scanID)
    try catalog.finishScan(scanID)

    let to = try makeTree([:])
    defer { try? files.removeItem(at: to) }
    var oldFolderStillThere = false

    try moveCatalog(from: from, to: to, persist: {
      oldFolderStillThere = files.fileExists(atPath: from.path)
    })

    // The persist ran before the removal of the old folder.
    #expect(oldFolderStillThere)
    #expect(!files.fileExists(atPath: from.path))
    // The catalog at the persisted place keeps the data.
    let moved = try SQLiteCatalog(databaseURL: to.appending(path: "catalog.sqlite"))
    #expect(try moved.sources().map(\.id) == [source.id])
    #expect(try moved.children(sourceID: source.id, parentID: nil, order: .name).map(\.name) == ["f.txt"])
  }

  /// A failure of the persist leaves the original data in place. The app can try the
  /// move again.
  @Test func failedPersistKeepsTheOriginalCatalog() throws {
    let files = FileManager.default
    let from = try makeTree(["previews/k/old.png": 6])
    defer { try? files.removeItem(at: from) }
    let catalog = try SQLiteCatalog(databaseURL: from.appending(path: "catalog.sqlite"))
    let source = try catalog.addSource(draft("Disk"))
    let scanID = try catalog.beginScan(sourceID: source.id)
    try catalog.append([file("f.txt", 3)], scanID: scanID)
    try catalog.finishScan(scanID)

    let to = try makeTree([:])
    defer { try? files.removeItem(at: to) }

    struct PersistError: Error {}
    #expect(throws: PersistError.self) {
      try moveCatalog(from: from, to: to, persist: { throw PersistError() })
    }

    // The original database opens and keeps its data.
    let reopened = try SQLiteCatalog(databaseURL: from.appending(path: "catalog.sqlite"))
    #expect(try reopened.sources().map(\.id) == [source.id])
    // The verified copy is already in the new place.
    #expect(files.fileExists(atPath: to.appending(path: "catalog.sqlite").path))
  }

  @Test func failedMoveLeavesOriginalIntact() throws {
    let files = FileManager.default
    let from = try makeTree(["previews/k/old.png": 6])
    let unreadable = from.appending(path: "previews/k/old.png")
    defer {
      // The test made the file unreadable. Restore it, or the remove fails.
      try? files.setAttributes([.posixPermissions: 0o644], ofItemAtPath: unreadable.path)
      try? files.removeItem(at: from)
    }
    let catalog = try SQLiteCatalog(databaseURL: from.appending(path: "catalog.sqlite"))
    let source = try catalog.addSource(draft("Disk"))
    let scanID = try catalog.beginScan(sourceID: source.id)
    try catalog.append([file("f.txt", 3)], scanID: scanID)
    try catalog.finishScan(scanID)

    let to = try makeTree([:])
    defer { try? files.removeItem(at: to) }

    // The copy of this preview file fails late in the copy step.
    try files.setAttributes([.posixPermissions: 0o000], ofItemAtPath: unreadable.path)

    #expect(throws: (any Error).self) { try moveCatalog(from: from, to: to) }

    // The original database opens and keeps its data.
    let reopened = try SQLiteCatalog(databaseURL: from.appending(path: "catalog.sqlite"))
    #expect(try reopened.sources().map(\.id) == [source.id])
    #expect(try reopened.children(sourceID: source.id, parentID: nil, order: .name).map(\.name) == ["f.txt"])
    // The preview file is still there.
    #expect(files.fileExists(atPath: unreadable.path))
    // The target holds nothing. The move cleaned the partial copy.
    #expect(try files.contentsOfDirectory(atPath: to.path).isEmpty)
  }

  @Test func exportDuringStagedScanOpensWithLiveData() throws {
    let folder = try makeTree([:])
    defer { try? FileManager.default.removeItem(at: folder) }
    let catalog = try SQLiteCatalog(databaseURL: folder.appending(path: "catalog.sqlite"))
    let source = try catalog.addSource(draft("Disk"))
    try scan(catalog, source, [file("old", 1)])
    // A staged scan writes rows, but the live data of the source does not change.
    let staged = try catalog.beginScan(sourceID: source.id)
    try catalog.append([file("new", 2)], scanID: staged)

    try catalog.export(to: folder.appending(path: "export.sqlite"))

    let exported = try SQLiteCatalog(databaseURL: folder.appending(path: "export.sqlite"))
    #expect(try exported.sources().map(\.id) == [source.id])
    #expect(try rootNames(exported, source) == ["old"])
    #expect(try rootNames(catalog, source) == ["old"])
  }

  // MARK: - Helpers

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

  private func lastName(_ path: String) -> String {
    String(decoding: path.utf8.split(separator: UInt8(ascii: "/")).last!, as: UTF8.self)
  }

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
}
