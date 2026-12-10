/// The visible rows of a folder tree, as one flat list.
///
/// A list view can then make only the rows that are on the screen.
public struct OutlineRows: Sendable {
  public struct Row: Sendable, Identifiable {
    public let entry: Entry
    /// The number of folders above the item.
    public let depth: Int
    public fileprivate(set) var isOpen: Bool
    /// The folder is open, but its items did not arrive yet.
    public fileprivate(set) var isLoading: Bool

    public var id: Int64 { entry.id }
  }

  public private(set) var rows: [Row] = []
  /// The items of the folders that were read.
  private var folders: [Int64: [Entry]] = [:]
  /// The open folders. This includes the folders that a closed folder hides.
  private var openFolders: Set<Int64> = []

  public init(top: [Entry]) {
    rows = visibleRows(top, depth: 0)
  }

  /// Opens a folder row. It gives true if the caller must read the items and call `insert`.
  public mutating func open(_ id: Int64) -> Bool {
    guard let index = index(of: id), rows[index].entry.isFolder, !rows[index].isOpen else {
      return false
    }
    openFolders.insert(id)
    rows[index].isOpen = true
    guard let items = folders[id] else {
      rows[index].isLoading = true
      return true
    }
    rows.insert(contentsOf: visibleRows(items, depth: rows[index].depth + 1), at: index + 1)
    return false
  }

  public mutating func close(_ id: Int64) {
    openFolders.remove(id)
    guard let index = index(of: id) else { return }
    rows[index].isOpen = false
    rows[index].isLoading = false
    rows.removeSubrange(descendants(of: index))
  }

  /// Adds the items of a folder. The rows show them only if the folder is open and visible.
  public mutating func insert(_ items: [Entry], under id: Int64) {
    folders[id] = items
    guard let index = index(of: id), rows[index].isOpen else { return }
    rows[index].isLoading = false
    rows.replaceSubrange(
      descendants(of: index), with: visibleRows(items, depth: rows[index].depth + 1))
  }

  /// Gives the visible items of the level of the selected row, in row order.
  ///
  /// Quick Look pages through these items. The content of the folders on that level
  /// is not part of the level. An unknown row gives no items.
  public func siblings(of id: Int64) -> [Entry] {
    guard let index = index(of: id) else { return [] }
    let depth = rows[index].depth
    var start = index
    while start > 0, rows[start - 1].depth >= depth { start -= 1 }
    var end = index
    while end < rows.count - 1, rows[end + 1].depth >= depth { end += 1 }
    return rows[start...end].filter { $0.depth == depth }.map(\.entry)
  }

  private func index(of id: Int64) -> Int? {
    rows.firstIndex { $0.entry.id == id }
  }

  private func descendants(of index: Int) -> Range<Int> {
    let depth = rows[index].depth
    let end = rows[(index + 1)...].firstIndex { $0.depth <= depth } ?? rows.endIndex
    return (index + 1)..<end
  }

  private func visibleRows(_ items: [Entry], depth: Int) -> [Row] {
    var result: [Row] = []
    result.reserveCapacity(items.count)
    append(items, depth: depth, to: &result)
    return result
  }

  private func append(_ items: [Entry], depth: Int, to result: inout [Row]) {
    for entry in items {
      let isOpen = openFolders.contains(entry.id)
      let children = folders[entry.id]
      result.append(
        Row(entry: entry, depth: depth, isOpen: isOpen, isLoading: isOpen && children == nil))
      if isOpen, let children {
        append(children, depth: depth + 1, to: &result)
      }
    }
  }
}
