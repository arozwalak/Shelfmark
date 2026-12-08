import Testing

@testable import ShelfmarkCore

struct OutlineRowsTests {
  @Test func showsTopItemsAsClosedRows() {
    let outline = OutlineRows(top: [folder(1), file(2)])

    #expect(lines(outline) == ["1", "2"])
  }

  @Test func openedFolderShowsItemsBelowItOneLevelDeeper() {
    var outline = OutlineRows(top: [folder(1), file(2)])

    let mustLoad = outline.open(1)
    #expect(mustLoad)
    #expect(lines(outline) == ["1 open loading", "2"])
    outline.insert([folder(3), file(4)], under: 1)

    #expect(lines(outline) == ["1 open", "  3", "  4", "2"])
  }

  @Test func closeRemovesAllLevelsAndOpenRestoresThemWithoutALoad() {
    var outline = nested()

    outline.close(1)
    #expect(lines(outline) == ["1", "2"])
    let mustLoad = outline.open(1)

    #expect(!mustLoad)
    #expect(lines(outline) == ["1 open", "  3 open", "    5", "  4", "2"])
  }

  @Test func itemsThatArriveAfterACloseStayHidden() {
    var outline = OutlineRows(top: [folder(1), file(2)])
    _ = outline.open(1)

    outline.close(1)
    outline.insert([file(3)], under: 1)

    #expect(lines(outline) == ["1", "2"])
    let mustLoad = outline.open(1)
    #expect(!mustLoad)
    #expect(lines(outline) == ["1 open", "  3", "2"])
  }

  @Test func secondInsertOfTheSameFolderDoesNotRepeatRows() {
    var outline = nested()

    outline.insert([folder(3), file(4)], under: 1)

    #expect(lines(outline) == ["1 open", "  3 open", "    5", "  4", "2"])
  }

  @Test func openIgnoresFilesAndUnknownRows() {
    var outline = OutlineRows(top: [file(2)])

    let loadFile = outline.open(2)
    let loadUnknown = outline.open(9)

    #expect(!loadFile)
    #expect(!loadUnknown)
    #expect(lines(outline) == ["2"])
  }

  /// Folder 1 and its folder 3 are open. File 2 is after folder 1.
  private func nested() -> OutlineRows {
    var outline = OutlineRows(top: [folder(1), file(2)])
    _ = outline.open(1)
    outline.insert([folder(3), file(4)], under: 1)
    _ = outline.open(3)
    outline.insert([file(5)], under: 3)
    return outline
  }

  private func lines(_ outline: OutlineRows) -> [String] {
    outline.rows.map { row in
      String(repeating: "  ", count: row.depth) + row.entry.name
        + (row.isOpen ? " open" : "") + (row.isLoading ? " loading" : "")
    }
  }

  private func folder(_ id: Int64) -> Entry { entry(id, isFolder: true) }

  private func file(_ id: Int64) -> Entry { entry(id, isFolder: false) }

  private func entry(_ id: Int64, isFolder: Bool) -> Entry {
    Entry(
      id: id, sourceID: 1, parentID: nil, name: "\(id)", isFolder: isFolder, size: 0,
      created: nil, modified: nil, ext: "", typeGroup: .other, fileID: nil, fingerprint: nil,
      previewKey: nil)
  }
}
