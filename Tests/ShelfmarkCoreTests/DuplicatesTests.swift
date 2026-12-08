import CryptoKit
import Foundation
import Synchronization
import Testing

@testable import ShelfmarkCore

struct DuplicatesTests {
  // MARK: - Reader

  @Test func groupsAcrossSources() throws {
    let (catalog, folder, one, two) = try makeCatalog()
    defer { try? FileManager.default.removeItem(at: folder) }
    try scan(
      catalog, one,
      [dir("a"), file("a/f.bin", 100, fileID: 1, fingerprint: fp(7)),
       dir("c"), file("c/f.bin", 100, fileID: 3, fingerprint: fp(7)),
       file("unique.bin", 100, fileID: 4, fingerprint: fp(8))])
    try scan(catalog, two, [dir("b"), file("b/f.bin", 100, fileID: 2, fingerprint: fp(7))])

    let groups = try catalog.duplicateGroups(minimumSize: 0, limit: 100, offset: 0)

    #expect(groups.count == 1)
    let group = try #require(groups.first)
    #expect(group.fingerprint == fp(7))
    #expect(group.size == 100)
    #expect(group.copies.count == 3)
    #expect(group.wastedBytes == 200)
    #expect(group.copies.allSatisfy { $0.entry.size == 100 })
    #expect(group.copies.map(\.sourceName).sorted() == ["One", "One", "Two"])
    #expect(Set(group.copies.map(\.path)) == ["a/f.bin", "c/f.bin", "b/f.bin"])
  }

  @Test func sameNameDifferentContentIsNotDuplicate() throws {
    let (catalog, folder, one, two) = try makeCatalog()
    defer { try? FileManager.default.removeItem(at: folder) }
    try scan(catalog, one, [file("report.txt", 10, fileID: 1, fingerprint: fp(1))])
    try scan(catalog, two, [file("report.txt", 10, fileID: 2, fingerprint: fp(2))])

    #expect(try catalog.duplicateGroups(minimumSize: 0, limit: 100, offset: 0).isEmpty)
  }

  @Test func ignoresEmptyAndBelowMinimum() throws {
    let (catalog, folder, one, two) = try makeCatalog()
    defer { try? FileManager.default.removeItem(at: folder) }
    // An empty file has a fingerprint here to show that the size rule stops it.
    try scan(
      catalog, one,
      [file("empty", 0, fileID: 1, fingerprint: fp(1)),
       file("tiny", 9, fileID: 2, fingerprint: fp(2)),
       file("big", 10, fileID: 6, fingerprint: fp(3))])
    try scan(
      catalog, two,
      [file("empty", 0, fileID: 3, fingerprint: fp(1)),
       file("tiny", 9, fileID: 4, fingerprint: fp(2)),
       file("big", 10, fileID: 5, fingerprint: fp(3))])

    #expect(try catalog.duplicateGroups(minimumSize: 10, limit: 100, offset: 0).count == 1)
    // An empty file is never a duplicate. With no minimum size, the tiny pair joins too.
    #expect(try catalog.duplicateGroups(minimumSize: 0, limit: 100, offset: 0).count == 2)
  }

  @Test func hardLinksCountOnce() throws {
    let (catalog, folder, one, two) = try makeCatalog()
    defer { try? FileManager.default.removeItem(at: folder) }
    // Two names of one file on the same volume carry the same file ID.
    try scan(
      catalog, one,
      [dir("a"), file("a/f.bin", 100, fileID: 5, fingerprint: fp(7)),
       dir("b"), file("b/f.bin", 100, fileID: 5, fingerprint: fp(7))])
    try scan(catalog, two, [dir("c"), file("c/f.bin", 100, fileID: 6, fingerprint: fp(7))])

    let groups = try catalog.duplicateGroups(minimumSize: 0, limit: 100, offset: 0)

    let group = try #require(groups.first)
    // The kept hard link is the first entry of the volume, so the second name drops.
    #expect(Set(group.copies.map(\.path)) == ["a/f.bin", "c/f.bin"])
    #expect(group.copies.count == 2)
    #expect(group.wastedBytes == 100)
  }

  @Test func folderSourceInsideDiskSourceCountsFileOnce() throws {
    let (catalog, folder, _, _) = try makeCatalog()
    defer { try? FileManager.default.removeItem(at: folder) }
    let disk = try catalog.addSource(draft("Disk", identity: .volume(uuid: "U1", subpath: "")))
    // The folder source is inside the disk and shares its volume UUID.
    let sub = try catalog.addSource(
      draft("Backup", identity: .volume(uuid: "U1", subpath: "backup")))
    let other = try catalog.addSource(draft("Other", identity: .volume(uuid: "U2", subpath: "")))
    try scan(catalog, disk, [file("f.bin", 100, fileID: 5, fingerprint: fp(7))])
    try scan(catalog, sub, [file("f.bin", 100, fileID: 5, fingerprint: fp(7))])
    try scan(catalog, other, [file("f.bin", 100, fileID: 6, fingerprint: fp(7))])

    let groups = try catalog.duplicateGroups(minimumSize: 0, limit: 100, offset: 0)

    let group = try #require(groups.first)
    #expect(group.copies.count == 2)
    #expect(group.wastedBytes == 100)
  }

  /// The SQL key and the Swift key must name the volume the same way. A miss
  /// here drops the group or makes one physical file count twice.
  @Test func namedUnnamedVolumeSourcesShareTheVolumeKey() throws {
    let (catalog, folder, _, _) = try makeCatalog()
    defer { try? FileManager.default.removeItem(at: folder) }
    let stick = try catalog.addSource(
      draft("Stick", identity: .unnamedVolume(name: "STICK", capacity: 64, subpath: "")))
    let backup = try catalog.addSource(
      draft("Backup", identity: .unnamedVolume(name: "STICK", capacity: 64, subpath: "sub")))
    let other = try catalog.addSource(draft("Other", identity: .volume(uuid: "U9", subpath: "")))
    try scan(catalog, stick, [file("f.bin", 100, fileID: 5, fingerprint: fp(7))])
    try scan(catalog, backup, [file("f.bin", 100, fileID: 5, fingerprint: fp(7))])
    try scan(catalog, other, [file("f.bin", 100, fileID: 6, fingerprint: fp(7))])

    let groups = try catalog.duplicateGroups(minimumSize: 0, limit: 100, offset: 0)

    let group = try #require(groups.first)
    #expect(group.copies.count == 2)
    #expect(group.wastedBytes == 100)
  }

  @Test func shareSourcesWithOneAddressShareTheVolumeKey() throws {
    let (catalog, folder, _, _) = try makeCatalog()
    defer { try? FileManager.default.removeItem(at: folder) }
    let share = try catalog.addSource(
      draft("Share", identity: .share(address: "smb://host/s", subpath: "")))
    let sub = try catalog.addSource(
      draft("ShareSub", identity: .share(address: "smb://host/s", subpath: "sub")))
    let other = try catalog.addSource(draft("Other", identity: .volume(uuid: "U9", subpath: "")))
    try scan(catalog, share, [file("f.bin", 100, fileID: 5, fingerprint: fp(7))])
    try scan(catalog, sub, [file("f.bin", 100, fileID: 5, fingerprint: fp(7))])
    try scan(catalog, other, [file("f.bin", 100, fileID: 6, fingerprint: fp(7))])

    let groups = try catalog.duplicateGroups(minimumSize: 0, limit: 100, offset: 0)

    let group = try #require(groups.first)
    #expect(group.copies.count == 2)
    #expect(group.wastedBytes == 100)
  }

  /// A file without a file ID counts per entry. Two such entries are two copies.
  @Test func countsEntriesWithoutFileIDPerEntry() throws {
    let (catalog, folder, one, _) = try makeCatalog()
    defer { try? FileManager.default.removeItem(at: folder) }
    try scan(
      catalog, one,
      [file("a.bin", 50, fingerprint: fp(7)), file("b.bin", 50, fingerprint: fp(7))])

    let groups = try catalog.duplicateGroups(minimumSize: 0, limit: 100, offset: 0)

    #expect(groups.count == 1)
    #expect(groups.first?.copies.count == 2)
  }

  @Test func sortsByWastedBytes() throws {
    let (catalog, folder, one, two) = try makeCatalog()
    defer { try? FileManager.default.removeItem(at: folder) }
    // Wasted bytes: fp(3) gives 40, fp(2) gives 30, fp(1) gives 10.
    try scan(
      catalog, one,
      [file("a1", 20, fileID: 1, fingerprint: fp(3)),
       file("a2", 20, fileID: 2, fingerprint: fp(3)),
       file("a4", 30, fileID: 4, fingerprint: fp(2)),
       file("a5", 10, fileID: 5, fingerprint: fp(1))])
    try scan(
      catalog, two,
      [file("b1", 20, fileID: 4, fingerprint: fp(3)),
       file("b2", 30, fileID: 5, fingerprint: fp(2)),
       file("b3", 10, fileID: 6, fingerprint: fp(1))])

    let groups = try catalog.duplicateGroups(minimumSize: 0, limit: 100, offset: 0)

    #expect(groups.map(\.wastedBytes) == [40, 30, 10])
  }

  @Test func pagesGroups() throws {
    let (catalog, folder, one, two) = try makeCatalog()
    defer { try? FileManager.default.removeItem(at: folder) }
    // Wasted bytes: fp(1) gives 20, fp(2) gives 10. Two pages of one group each.
    try scan(
      catalog, one,
      [file("a", 20, fileID: 1, fingerprint: fp(1)),
       file("c", 10, fileID: 2, fingerprint: fp(2))])
    try scan(
      catalog, two,
      [file("b", 20, fileID: 3, fingerprint: fp(1)),
       file("d", 10, fileID: 4, fingerprint: fp(2))])

    let first = try catalog.duplicateGroups(minimumSize: 0, limit: 1, offset: 0)
    let second = try catalog.duplicateGroups(minimumSize: 0, limit: 1, offset: 1)

    #expect(first.map(\.fingerprint) == [fp(1)])
    #expect(second.map(\.fingerprint) == [fp(2)])
  }

  // MARK: - Verifier

  @Test func verifyConfirmsIdenticalCopies() throws {
    let (copies, verifier) = try makeRealCopies()
    defer { copies.remove() }

    let result = try verifier.verify(copies.group)

    #expect(result.confirmed.map { $0.map(\.entry.name) } == [["a.bin", "b.bin"]])
    #expect(result.unavailable.isEmpty)
  }

  /// Each copy hashes alone. The changed byte sits outside the samples of the
  /// fingerprinter, so the fingerprints of the copies stay equal.
  @Test func verifySplitsSampleCollisions() throws {
    let (copies, verifier) = try makeRealCopies(changeByte: 100_000)
    defer { copies.remove() }

    let result = try verifier.verify(copies.group)

    #expect(result.confirmed.isEmpty)
    #expect(Set(result.unavailable.map(\.entry.name)) == ["a.bin", "b.bin"])
  }

  @Test func verifyReportsOfflineCopies() throws {
    let (copies, verifier) = try makeRealCopies(extraCopy: true, offlineSource: 2)
    defer { copies.remove() }

    let result = try verifier.verify(copies.group)

    #expect(result.confirmed.map { $0.map(\.entry.name) } == [["a.bin", "a2.bin"]])
    #expect(result.unavailable.map(\.entry.name) == ["b.bin"])
  }

  @Test func verifyDoesNotConfirmChangedOrMissingFile() throws {
    let (copies, verifier) = try makeRealCopies()
    defer { copies.remove() }
    let catalog = copies.catalog
    // A third copy whose file is gone.
    let missing = try catalog.addSource(draft("Three", identity: .volume(uuid: "U3", subpath: "")))
    try scan(
      catalog, missing,
      [file("gone.bin", copies.size, fileID: 9, fingerprint: copies.group.fingerprint)])
    // A fourth copy that changed after the scan.
    let changedRoot = try TempContents()
    defer { changedRoot.remove() }
    try changedRoot.write("changed.bin", content: Data(repeating: 9, count: Int(copies.size)))
    let changedSource = try catalog.addSource(
      draft("Four", identity: .volume(uuid: "U4", subpath: "")))
    try scan(
      catalog, changedSource,
      [file("changed.bin", copies.size, fileID: 8, fingerprint: copies.group.fingerprint)])
    var rootMap = copies.roots
    rootMap[missing.id] = nil
    rootMap[changedSource.id] = changedRoot.url
    let roots = rootMap

    var copiesList = copies.group.copies
    copiesList.append(
      SearchHit(
        entry: Self.entry(sourceID: missing.id, name: "gone.bin", size: copies.size),
        sourceName: "Three", path: "gone.bin"))
    copiesList.append(
      SearchHit(
        entry: Self.entry(sourceID: changedSource.id, name: "changed.bin", size: copies.size),
        sourceName: "Four", path: "changed.bin"))
    let verifierWithAll = DuplicateVerifier(
      hasher: SHA256FullHasher(), rootOf: { roots[$0] })
    let result = try verifierWithAll.verify(
      DuplicateGroup(fingerprint: copies.group.fingerprint, size: copies.size, copies: copiesList))

    #expect(Set(result.confirmed.flatMap { $0.map(\.entry.name) }) == ["a.bin", "b.bin"])
    #expect(Set(result.unavailable.map(\.entry.name)) == ["gone.bin", "changed.bin"])
  }

  // MARK: - Helpers

  private func fp(_ byte: UInt8) -> Data { Data([byte]) }

  private func draft(_ name: String, identity: SourceIdentity) -> SourceDraft {
    SourceDraft(
      kind: .disk, name: name, identity: identity, capacity: 1000, freeSpace: 400,
      excludes: [], previewsEnabled: true)
  }

  private func file(
    _ path: String, _ size: Int64, fileID: UInt64? = nil, fingerprint: Data? = nil
  ) -> NewEntry {
    NewEntry(
      walked: WalkedEntry(relativePath: path, name: lastName(path), size: size, fileID: fileID),
      fingerprint: fingerprint)
  }

  private func dir(_ path: String) -> NewEntry {
    NewEntry(walked: WalkedEntry(relativePath: path, name: lastName(path), isFolder: true))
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

  /// Gives a catalog with the disks One and Two. The caller removes the temporary folder.
  private func makeCatalog() throws -> (SQLiteCatalog, URL, Source, Source) {
    let folder = try makeTree([:])
    let catalog = try SQLiteCatalog(databaseURL: folder.appending(path: "catalog.sqlite"))
    let one = try catalog.addSource(draft("One", identity: .volume(uuid: "U1", subpath: "")))
    let two = try catalog.addSource(draft("Two", identity: .volume(uuid: "U2", subpath: "")))
    return (catalog, folder, one, two)
  }

  private static func entry(sourceID: Int64, name: String, size: Int64) -> Entry {
    Entry(
      id: Self.nextID(), sourceID: sourceID, parentID: nil, name: name,
      isFolder: false, size: size, created: nil, modified: nil, ext: "", typeGroup: .other,
      fileID: nil, fingerprint: nil, previewKey: nil)
  }

  private static let ids = Mutex<Int64>(0)

  /// Gives a new ID for a made entry. IDs never repeat.
  private static func nextID() -> Int64 {
    ids.withLock { current in
      current += 1
      return current
    }
  }

  /// Content where each byte differs from its neighbors, as in `FingerprintTests`.
  private static func pattern(_ size: Int) -> Data {
    var data = Data(count: size)
    data.withUnsafeMutableBytes { buffer in
      for index in 0..<size { buffer[index] = UInt8(truncatingIfNeeded: index) }
    }
    return data
  }

  /// Gives the fixture of two real 1 MiB files that have equal fingerprints.
  ///
  /// `changeByte` changes the second file outside the samples of the fingerprinter.
  /// `extraCopy` adds a third equal file under the first source. `offlineSource: 2`
  /// gives source Two no root.
  private func makeRealCopies(
    changeByte: Int? = nil, extraCopy: Bool = false, offlineSource: Int = 0
  ) throws -> (RealCopies, DuplicateVerifier) {
    let (catalog, folder, one, two) = try makeCatalog()
    let size = 1 << 20
    let content = Self.pattern(size)
    let contents = try TempContents()
    try contents.write("one/a.bin", content: content)
    try contents.write("two/b.bin", content: content)
    if let changeByte {
      var changed = content
      changed[changeByte] ^= 0xFF
      try contents.write("two/b.bin", content: changed)
    }
    let fingerprinter = SampleFingerprinter()
    let fingerprint = try fingerprinter.fingerprint(
      of: contents.url.appending(path: "one/a.bin"), size: Int64(size))
    // Equal fingerprints need equal content. A change must sit outside the samples.
    let other = try fingerprinter.fingerprint(
      of: contents.url.appending(path: "two/b.bin"), size: Int64(size))
    #expect(fingerprint == other)

    var entriesOne =
      [file("a.bin", Int64(size), fileID: 1, fingerprint: fingerprint)]
    var copies = [
      SearchHit(
        entry: Self.entry(sourceID: one.id, name: "a.bin", size: Int64(size)),
        sourceName: "One", path: "a.bin"),
      SearchHit(
        entry: Self.entry(sourceID: two.id, name: "b.bin", size: Int64(size)),
        sourceName: "Two", path: "b.bin"),
    ]
    if extraCopy {
      try contents.write("one/a2.bin", content: content)
      entriesOne.append(file("a2.bin", Int64(size), fileID: 7, fingerprint: fingerprint))
      copies.append(
        SearchHit(
          entry: Self.entry(sourceID: one.id, name: "a2.bin", size: Int64(size)),
          sourceName: "One", path: "a2.bin"))
    }
    try scan(catalog, one, entriesOne)
    try scan(
      catalog, two, [file("b.bin", Int64(size), fileID: 2, fingerprint: fingerprint)])

    var rootMap = [one.id: contents.url.appending(path: "one")]
    if offlineSource != 2 { rootMap[two.id] = contents.url.appending(path: "two") }
    let roots = rootMap
    let group = DuplicateGroup(
      fingerprint: fingerprint, size: Int64(size), copies: copies)
    let verifier = DuplicateVerifier(hasher: SHA256FullHasher(), rootOf: { roots[$0] })
    return (
      RealCopies(
        catalog: catalog, folder: folder, roots: roots, group: group, size: Int64(size),
        contents: contents),
      verifier
    )
  }
}

/// The state of `makeRealCopies`. The caller removes it.
private struct RealCopies {
  let catalog: SQLiteCatalog
  let folder: URL
  let roots: [Int64: URL]
  let group: DuplicateGroup
  let size: Int64
  /// Holds the temp files alive. The caller removes it with the catalog folder.
  let contents: TempContents

  func remove() {
    try? FileManager.default.removeItem(at: folder)
    contents.remove()
  }
}

/// Writes real files under a temporary URL. The caller removes the folder.
private final class TempContents: @unchecked Sendable {
  let url = FileManager.default.temporaryDirectory
    .appending(path: "shelfmark-\(UUID().uuidString)")

  init() throws {
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
  }

  /// Writes `content` at `relative` and makes every folder on the path.
  func write(_ relative: String, content: Data) throws {
    let file = url.appending(path: relative)
    try FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try content.write(to: file)
  }

  func remove() {
    try? FileManager.default.removeItem(at: url)
  }
}
