import Foundation
import Testing

@testable import ShelfmarkCore

/// The browse size sort: biggest folders and files first, names break ties.
struct ChildOrderTests {
  private func catalogWithSource() throws -> (SQLiteCatalog, URL, Source) {
    let folder = try makeTree([:])
    let catalog = try SQLiteCatalog(databaseURL: folder.appending(path: "catalog.sqlite"))
    let source = try catalog.addSource(
      SourceDraft(kind: .disk, name: "Disk", identity: .volume(uuid: "U", subpath: "")))
    return (catalog, folder, source)
  }

  /// Finishes a scan over `entries`.
  @discardableResult
  private func scan(_ catalog: SQLiteCatalog, _ source: Source, _ entries: [WalkEvent]) throws
    -> Int64
  {
    let id = try catalog.beginScan(sourceID: source.id)
    try catalog.append(entries.compactMap { if case .entry(let e) = $0 { return NewEntry(walked: e) }; return nil }, scanID: id)
    try catalog.finishScan(id)
    return id
  }

  private func dir(_ path: String) -> WalkEvent {
    .entry(WalkedEntry(relativePath: path, name: lastName(path), isFolder: true))
  }

  private func file(_ path: String, _ size: Int64) -> WalkEvent {
    .entry(WalkedEntry(relativePath: path, name: lastName(path), size: size))
  }

  private func lastName(_ path: String) -> String {
    String(decoding: path.utf8.split(separator: UInt8(ascii: "/")).last!, as: UTF8.self)
  }

  @Test func sizeDescendingOrdersFoldersByTheirSums() throws {
    let (catalog, folder, source) = try catalogWithSource()
    defer { try? FileManager.default.removeItem(at: folder) }
    try scan(catalog, source, [dir("alpha"), file("alpha/big", 900), dir("zeta"), file("zeta/big", 400), file("beta", 700)])

    let ordered = try catalog.children(
      sourceID: source.id, parentID: nil, order: .sizeDescending)
    #expect(ordered.map(\.name) == ["alpha", "beta", "zeta"])
  }

  @Test func sizeDescendingCoversFilesAndFoldersTogether() throws {
    let (catalog, folder, source) = try catalogWithSource()
    defer { try? FileManager.default.removeItem(at: folder) }
    try scan(catalog, source, [file("beta", 9), file("alpha", 1)])

    let ordered = try catalog.children(
      sourceID: source.id, parentID: nil, order: .sizeDescending)
    #expect(ordered.map(\.name) == ["beta", "alpha"])
  }

  @Test func nameStaysTheDefaultOrder() throws {
    let (catalog, folder, source) = try catalogWithSource()
    defer { try? FileManager.default.removeItem(at: folder) }
    try scan(catalog, source, [file("beta", 9), file("alpha", 1)])

    let ordered = try catalog.children(
      sourceID: source.id, parentID: nil, order: .name)
    #expect(ordered.map(\.name) == ["alpha", "beta"])
  }
}
