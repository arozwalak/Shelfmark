import AppKit
import Quartz
import ShelfmarkCore

/// Opens the Quick Look panel of macOS, like Finder does on the spacebar.
@MainActor
final class QuickLookPanel {
  /// One preview item. A stored preview shows the name of its real file.
  fileprivate final class PanelItem: NSObject {
    let item: QuickLookItem
    let name: String

    init(_ item: QuickLookItem, name: String) {
      self.item = item
      self.name = name
    }
  }

  private final class Source: NSObject, QLPreviewPanelDataSource, QLPreviewPanelDelegate {
    var items: [PanelItem] = []

    func numberOfPreviewItems(in panel: QLPreviewPanel!) -> Int { items.count }

    func previewPanel(_ panel: QLPreviewPanel!, previewItemAt index: Int) -> (any QLPreviewItem)! {
      items[index]
    }
  }

  private let source = Source()

  /// Shows the items of one list. The panel opens at the item `start`.
  ///
  /// The items are the siblings of the selection, so the arrow keys page like in Finder.
  func open(_ items: [(item: QuickLookItem, name: String)], start: Int) {
    guard items.indices.contains(start) else { return }
    source.items = items.map { PanelItem($0.item, name: $0.name) }
    guard let panel = QLPreviewPanel.shared() else { return }
    panel.dataSource = source
    panel.delegate = source
    panel.currentPreviewItemIndex = start
    panel.makeKeyAndOrderFront(nil)
  }
}

/// The conformance that gives the panel the URL and the title of one item.
extension QuickLookPanel.PanelItem: QLPreviewItem {
  var previewItemURL: URL? { item.url }
  var previewItemTitle: String? { item.isStoredPreview ? name : nil }
}
