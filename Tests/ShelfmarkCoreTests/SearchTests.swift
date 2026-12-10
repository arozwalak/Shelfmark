import Foundation
import Testing

@testable import ShelfmarkCore

struct SearchTests {
  @Test func findsSubstringInFileAndFolderNames() throws {
    let (catalog, folder, source) = try catalogWithSource()
    defer { try? FileManager.default.removeItem(at: folder) }
    try scan(
      catalog, source,
      [dir("a2384"), file("b2384.txt", 1), file("IMG_2384.JPG", 2), file("other.txt", 3)])

    let hits = try catalog.search(SearchQuery(text: "2384"), limit: 100, offset: 0)
    #expect(Set(hits.map(\.entry.name)) == ["a2384", "b2384.txt", "IMG_2384.JPG"])
    #expect(hits.allSatisfy { $0.sourceName == "One" })
    #expect(hits.allSatisfy { $0.id == $0.entry.id })

    // Pagination with a sort that defines an order.
    let firstPage = try catalog.search(
      SearchQuery(text: "2384", sort: .name), limit: 2, offset: 0)
    #expect(firstPage.map(\.entry.name) == ["a2384", "b2384.txt"])
    let secondPage = try catalog.search(
      SearchQuery(text: "2384", sort: .name), limit: 2, offset: 2)
    #expect(secondPage.map(\.entry.name) == ["IMG_2384.JPG"])
  }

  @Test func filtersByExtensionTypeSizeKindSource() throws {
    let (catalog, folder, source) = try catalogWithSource()
    defer { try? FileManager.default.removeItem(at: folder) }
    let second = try catalog.addSource(draft("Two"))
    try scan(
      catalog, source,
      [dir("folder"), dir("small"), file("a.jpg", 10), file("b.mov", 100),
       file("c.flac", 200), file("d.jpg", 300), file("e.txt", 500)])
    try scan(catalog, second, [file("f.png", 10)])

    #expect(
      try names(catalog.search(SearchQuery(extensions: ["jpg"]), limit: 100, offset: 0))
        == ["a.jpg", "d.jpg"])
    #expect(
      try names(catalog.search(SearchQuery(typeGroups: [.video]), limit: 100, offset: 0))
        == ["b.mov"])
    #expect(
      try names(catalog.search(SearchQuery(minSize: 100, kind: .files), limit: 100, offset: 0))
        == ["b.mov", "c.flac", "d.jpg", "e.txt"])
    #expect(
      try names(catalog.search(SearchQuery(maxSize: 150, kind: .files), limit: 100, offset: 0))
        == ["a.jpg", "b.mov", "f.png"])
    #expect(
      try names(catalog.search(SearchQuery(kind: .folders), limit: 100, offset: 0))
        == ["folder", "small"])
    #expect(
      try names(catalog.search(SearchQuery(sourceIDs: [second.id]), limit: 100, offset: 0))
        == ["f.png"])
    #expect(
      try names(
        catalog.search(
          SearchQuery(
            text: "d", extensions: ["jpg"], typeGroups: [.image], minSize: 150,
            kind: .files, sourceIDs: [source.id]),
          limit: 100, offset: 0)) == ["d.jpg"])
  }

  @Test func extensionFilterIgnoresCase() throws {
    let (catalog, folder, source) = try catalogWithSource()
    defer { try? FileManager.default.removeItem(at: folder) }
    try scan(catalog, source, [file("a.jpg", 1), file("b.png", 2)])

    #expect(
      try names(catalog.search(SearchQuery(extensions: ["JPG"]), limit: 100, offset: 0))
        == ["a.jpg"])
    #expect(
      try catalog.search(SearchQuery(extensions: ["EpU"]), limit: 100, offset: 0).isEmpty)
  }

  @Test func treatsSpecialCharactersLiterally() throws {
    let (catalog, folder, source) = try catalogWithSource()
    defer { try? FileManager.default.removeItem(at: folder) }
    try scan(
      catalog, source,
      [file("a*b.txt", 1), file("a-b.txt", 2), file("a%b.txt", 3), file("a\"b.txt", 4)])

    for text in ["a*b", "a-b", "a%b", "a\"b"] {
      let hits = try catalog.search(SearchQuery(text: text), limit: 100, offset: 0)
      #expect(names(hits) == ["\(text).txt"], "query \(text)")
    }
  }

  /// The table headers of the search screen sort in four directions.
  @Test func sortsInFourDirectionsAndBreaksTiesStably() throws {
    let (catalog, folder, source) = try catalogWithSource()
    defer { try? FileManager.default.removeItem(at: folder) }
    // Insertion order: 9, 1, 9. Equal sizes keep their name order.
    try scan(
      catalog, source, [file("zeta.txt", 9), file("alpha.txt", 1), file("beta.txt", 9)])

    #expect(
      try names(catalog.search(SearchQuery(sort: .nameDescending), limit: 100, offset: 0))
        == ["zeta.txt", "beta.txt", "alpha.txt"])
    #expect(
      try names(catalog.search(SearchQuery(sort: .sizeAscending), limit: 100, offset: 0))
        == ["alpha.txt", "beta.txt", "zeta.txt"])
    #expect(
      try names(catalog.search(SearchQuery(sort: .sizeDescending), limit: 100, offset: 0))
        == ["zeta.txt", "beta.txt", "alpha.txt"])
    #expect(
      try names(catalog.search(SearchQuery(sort: .name), limit: 100, offset: 0))
        == ["alpha.txt", "beta.txt", "zeta.txt"])
  }

  /// The Source column of the search table sorts by the name of the source.
  @Test func sortsBySourceNameStably() throws {
    let folder = try makeTree([:])
    defer { try? FileManager.default.removeItem(at: folder) }
    let catalog = try SQLiteCatalog(databaseURL: folder.appending(path: "catalog.sqlite"))
    for name in ["Beta", "Alpha"] {
      let source = try catalog.addSource(
        SourceDraft(
          kind: .disk, name: name, identity: .volume(uuid: "U-\(name)", subpath: ""),
          capacity: 1000, freeSpace: 400, excludes: [], previewsEnabled: true))
      try scan(catalog, source, [file("\(name)-z.txt", 1), file("\(name)-a.txt", 2)])
    }

    #expect(
      try names(catalog.search(SearchQuery(sort: .sourceAscending), limit: 100, offset: 0))
        == ["Alpha-a.txt", "Alpha-z.txt", "Beta-a.txt", "Beta-z.txt"])
    #expect(
      try names(catalog.search(SearchQuery(sort: .sourceDescending), limit: 100, offset: 0))
        == ["Beta-z.txt", "Beta-a.txt", "Alpha-z.txt", "Alpha-a.txt"])
  }

  @Test func findsDecomposedPolishNames() throws {
    let (catalog, folder, source) = try catalogWithSource()
    defer { try? FileManager.default.removeItem(at: folder) }
    // The name arrives from the disk in NFD form: Z+dot, o+acute, L-stroke, c+acute.
    let stored = "Z\u{307}o\u{301}\u{142}c\u{301}.txt"
    try scan(catalog, source, [file(stored, 1)])

    for text in ["żół", "ŻÓ", "ł"] {
      let hits = try catalog.search(SearchQuery(text: text), limit: 100, offset: 0)
      #expect(names(hits) == [stored], "query \(text)")
    }
  }

  @Test func hidesUnfinishedScanRows() throws {
    let (catalog, folder, source) = try catalogWithSource()
    defer { try? FileManager.default.removeItem(at: folder) }
    try scan(catalog, source, [file("live.txt", 1)])
    let staged = try catalog.beginScan(sourceID: source.id)
    try catalog.append([file("staged hidden.txt", 2)], scanID: staged)

    #expect(
      try catalog.search(SearchQuery(text: "hidden"), limit: 100, offset: 0).isEmpty)
    #expect(
      names(try catalog.search(SearchQuery(text: "live"), limit: 100, offset: 0)) == ["live.txt"])
    #expect(try catalog.search(SearchQuery(), limit: 100, offset: 0).count == 1)
  }

  @Test func buildsPathFromParents() throws {
    let (catalog, folder, source) = try catalogWithSource()
    defer { try? FileManager.default.removeItem(at: folder) }
    try scan(catalog, source, [dir("a"), dir("a/b"), file("a/b/c.txt", 1)])

    let fileHit = try #require(
      try catalog.search(SearchQuery(text: "c.txt"), limit: 100, offset: 0).first)
    #expect(fileHit.path == "a/b/c.txt")

    let folderHit = try catalog.search(SearchQuery(text: "b"), limit: 100, offset: 0)
    #expect(folderHit.map(\.path) == ["a/b"])

    let rootHit = try catalog.search(SearchQuery(text: "a"), limit: 100, offset: 0)
    #expect(rootHit.map(\.path) == ["a"])
  }

  /// The browse screen gives one selected entry a path. The names keep their stored bytes.
  @Test func givesThePathOfAChosenEntry() throws {
    let (catalog, folder, source) = try catalogWithSource()
    defer { try? FileManager.default.removeItem(at: folder) }
    try scan(
      catalog, source, [dir("\u{C9}"), file("\u{C9}/f.txt", 1), file("top", 2)])

    let chosen = try #require(try catalog.search(SearchQuery(text: "f.txt"), limit: 10, offset: 0).first)
    #expect(try catalog.path(of: chosen.entry) == "\u{C9}/f.txt")
    let top = try #require(
      try catalog.search(SearchQuery(text: "top"), limit: 10, offset: 0).first)
    #expect(try catalog.path(of: top.entry) == "top")
  }

  @Test func classifiesTypes() throws {
    let (catalog, folder, source) = try catalogWithSource()
    defer { try? FileManager.default.removeItem(at: folder) }
    try scan(
      catalog, source,
      [file("a.jpg", 1), file("b.heic", 1), file("c.nef", 1), file("d.mov", 1),
       file("e.flac", 1), file("f.pdf", 1), file("g.zip", 1), file("h.xyz", 1)])

    let hits = try catalog.search(SearchQuery(), limit: 100, offset: 0)
    let groups = Dictionary(hits.map { ($0.entry.name, $0.entry.typeGroup) }) { first, _ in first }
    #expect(groups["a.jpg"] == .image)
    #expect(groups["b.heic"] == .image)
    #expect(groups["c.nef"] == .image)
    #expect(groups["d.mov"] == .video)
    #expect(groups["e.flac"] == .audio)
    #expect(groups["f.pdf"] == .document)
    #expect(groups["g.zip"] == .archive)
    #expect(groups["h.xyz"] == .other)
  }

  // MARK: - Helpers

  private func names(_ hits: [SearchHit]) -> Set<String> {
    Set(hits.map(\.entry.name))
  }

  /// Gives a ready catalog with one source. The caller removes the temporary folder.
  private func catalogWithSource() throws -> (SQLiteCatalog, URL, Source) {
    let folder = try makeTree([:])
    let catalog = try SQLiteCatalog(databaseURL: folder.appending(path: "catalog.sqlite"))
    return (catalog, folder, try catalog.addSource(draft("One")))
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

  private func draft(_ name: String) -> SourceDraft {
    SourceDraft(
      kind: .disk, name: name, identity: .volume(uuid: "U-\(name)", subpath: ""),
      capacity: 1000, freeSpace: 400, excludes: [], previewsEnabled: true)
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