import AppKit
import ShelfmarkCore
import SwiftUI

/// The folder tree of the selected source, with the state of its scan.
struct BrowserView: View {
  let model: AppModel
  let quickLook: QuickLookPanel

  @Environment(\.theme) private var theme
  /// The order of the items in the folder tree. The size order shows the
  /// biggest folders first, so the space hogs are one glance away.
  @AppStorage(ChildOrder.storageKey) private var order: ChildOrder = .name

  var body: some View {
    if let source = model.selectedSource {
      VStack(spacing: 0) {
        if model.isScanning(source.id) {
          ScanStatusView(model: model, id: source.id)
          Divider()
        }
        if let report = model.reports[source.id], !report.unreadable.isEmpty {
          UnreadableView(paths: report.unreadable)
            .id(source.id)
          Divider()
        }
        if source.lastScan != nil {
          // A new scan gives new entry IDs. Thus the view must read the tree again.
          FolderOutline(model: model, source: source, quickLook: quickLook, order: $order)
            .id("\(source.id) \(source.lastScan?.timeIntervalSince1970 ?? 0) \(order)")
        } else {
          ContentUnavailableView {
            Label("Not Scanned", systemImage: "externaldrive.badge.questionmark")
          } actions: {
            Button("Scan") { model.scan(source) }
              .disabled(model.roots[source.id] == nil || !model.canScan(source.id))
          }
        }
      }
      .background(BlueprintBackground())
      .navigationTitle(Text(source.name))
      .navigationSubtitle(
        Text(model.roots[source.id]?.path ?? "Offline")
          .foregroundStyle(theme.textSecondary))
      .toolbar {
        ToolbarItemGroup(placement: .navigation) {
          Picker("Sort", selection: $order) {
            Text("Name").tag(ChildOrder.name)
            Text("Size").tag(ChildOrder.sizeDescending)
          }
          .pickerStyle(.segmented)
          .frame(width: 130)
        }
      }
    } else {
      ContentUnavailableView(
        "No Source Selected", systemImage: "sidebar.left",
        description: Text("Add a disk, a network share or a folder, then scan it."))
        .background(BlueprintBackground())
    }
  }
}

private struct ScanStatusView: View {
  let model: AppModel
  let id: Int64

  @Environment(\.theme) private var theme

  var body: some View {
    HStack {
      ProgressView().controlSize(.small)
      VStack(alignment: .leading) {
        if let progress = model.progress[id] {
          Text(
            "\(progress.files.formatted()) files, \(progress.folders.formatted()) folders, \(progress.bytes.formatted(.byteCount(style: .file)))"
          )
          Text(progress.currentPath)
            .font(.caption).foregroundStyle(theme.textSecondary)
            .lineLimit(1).truncationMode(.middle)
        } else {
          Text("Starting the scan…")
        }
      }
      Spacer()
      Button("Cancel") { model.cancelScan(id) }
    }
    .padding(8)
  }
}

/// Tells which items the last scan cannot read.
private struct UnreadableView: View {
  private static let settingsPane = URL(
    string: "x-apple.systempreferences:com.apple.preference.security?Privacy_AllFiles")!

  let paths: [String]
  @State private var isExpanded = false

  var body: some View {
    VStack(alignment: .leading) {
      HStack {
        Label(
          "The last scan cannot read \(paths.count.formatted()) items.",
          systemImage: "exclamationmark.triangle")
        Spacer()
        Button(isExpanded ? "Hide List" : "Show List") { isExpanded.toggle() }
        Button("Open Full Disk Access Settings") { NSWorkspace.shared.open(Self.settingsPane) }
      }
      if isExpanded {
        List(paths.indices, id: \.self) { index in
          Text(paths[index]).textSelection(.enabled)
        }
        .frame(height: 160)
      }
    }
    .padding(8)
  }
}

/// Reads the folders of the outline when the user opens them.
@MainActor @Observable
private final class FolderTree {
  private(set) var outline: OutlineRows?
  private(set) var didFail = false

  private let model: AppModel
  private let sourceID: Int64
  private let order: ChildOrder

  init(model: AppModel, sourceID: Int64, order: ChildOrder) {
    self.model = model
    self.sourceID = sourceID
    self.order = order
  }

  func loadTop() async {
    guard outline == nil else { return }
    let items = await model.children(sourceID: sourceID, parentID: nil, order: order)
    outline = items.map { OutlineRows(top: $0) }
    didFail = items == nil
  }

  func toggle(_ row: OutlineRows.Row) {
    let id = row.id
    guard !row.isOpen else {
      outline?.close(id)
      return
    }
    guard outline?.open(id) == true else { return }
    Task {
      if let items = await model.children(sourceID: sourceID, parentID: id, order: order) {
        outline?.insert(items, under: id)
      } else {
        outline?.close(id)
      }
    }
  }
}

/// The sort bar of the browse screen: name or size, above the tree.
private struct SortBar: View {
  @Binding var order: ChildOrder

  @Environment(\.theme) private var theme

  var body: some View {
    HStack {
      Spacer()
      Picker("Sort", selection: $order) {
        Text("Name").tag(ChildOrder.name)
        Text("Size").tag(ChildOrder.sizeDescending)
      }
      .pickerStyle(.segmented)
      .frame(width: 150)
      .padding(.horizontal, Theme.spacingL)
      .padding(.vertical, 6)
    }
  }
}

private struct FolderOutline: View {
  let model: AppModel
  let source: Source
  let quickLook: QuickLookPanel
  let order: Binding<ChildOrder>
  @State private var tree: FolderTree
  @State private var selection: Int64?
  @State private var hit: SearchHit?

  /// The stored width of the inspector panel. The grip clamps the stored value.
  @AppStorage(PanelWidths.inspectorKey) private var inspectorWidth =
    Double(PanelWidths.inspectorDefault)

  @Environment(\.theme) private var theme

  init(model: AppModel, source: Source, quickLook: QuickLookPanel, order: Binding<ChildOrder>) {
    self.model = model
    self.source = source
    self.quickLook = quickLook
    self.order = order
    _tree = State(initialValue: FolderTree(model: model, sourceID: source.id, order: order.wrappedValue))
  }

  var body: some View {
    HStack(spacing: 0) {
      listColumn
      PanelGrip(
        width: inspectorWidthBinding,
        min: PanelWidths.inspectorMin,
        max: PanelWidths.inspectorMax,
        default: PanelWidths.inspectorDefault,
        direction: .trailing)
      inspectorColumn
    }
  }

  /// The folder tree. The permanent inspector sits right of it.
  @ViewBuilder
  private var listColumn: some View {
    List(selection: $selection) {
      ForEach(tree.outline?.rows ?? []) { row in
        EntryRow(row: row, isHighlighted: selection == row.id) { tree.toggle(row) }
          .tag(row.id)
          .treeRowInsets()
      }
    }
    .tint(theme.thumb)
    .scrollContentBackground(.hidden)
    .scrollIndicators(.hidden)
    .blueprintScrollbar()
    .overlay {
      if tree.didFail {
        ContentUnavailableView("Cannot Read the Catalog", systemImage: "exclamationmark.triangle")
      } else if let outline = tree.outline {
        if outline.rows.isEmpty { ContentUnavailableView("No Items", systemImage: "folder") }
      } else {
        ProgressView()
      }
    }
    .task { await tree.loadTop() }
    .onChange(of: selection, initial: false) { _, selected in
      read(selected)
    }
    // The spacebar opens Quick Look, like in Finder. The items are the siblings of
    // the selected row on its level, so the arrow keys page like in Finder.
    .onKeyPress(.space) {
      openQuickLook()
      return .handled
    }
    // Finder arrow keys. Right opens the selected folder. Left closes it, and on a
    // closed folder it selects the parent.
    .onKeyPress(.rightArrow) {
      arrow(expand: true)
      return .handled
    }
    .onKeyPress(.leftArrow) {
      arrow(expand: false)
      return .handled
    }
  }

  /// The permanent details column. It shows "No Selection" when no row is selected.
  ///
  /// The stored width is the read source. The grip writes it, so the panel follows
  /// each drag change and the width persists live.
  private var inspectorColumn: some View {
    InspectorView(model: model, hit: hit)
      .frame(width: CGFloat(inspectorWidth))
      .background(theme.panel.opacity(0.35))
  }

  /// Bridges the stored Double width to the CGFloat binding that the grip drives.
  private var inspectorWidthBinding: Binding<CGFloat> {
    Binding(
      get: { CGFloat(inspectorWidth) },
      set: { inspectorWidth = Double($0) })
  }

  /// Opens Quick Look for the selected row. A selection with nothing to show does nothing.
  private func openQuickLook() {
    guard let selected = selection,
      let row = tree.outline?.rows.first(where: { $0.id == selected }),
      let siblings = tree.outline?.siblings(of: row.id), !siblings.isEmpty
    else { return }
    let source = source
    Task {
      if let found = await model.quickLookItems(of: source, siblings, startID: row.id) {
        quickLook.open(found.items, start: found.start)
      }
    }
  }

  /// Opens or closes the selected folder with the arrows of Finder.
  private func arrow(expand: Bool) {
    guard let selected = selection,
      let row = tree.outline?.rows.first(where: { $0.id == selected })
    else { return }
    if expand {
      if row.entry.isFolder, !row.isOpen { tree.toggle(row) }
    } else if row.isOpen {
      tree.toggle(row)
    } else if let parent = row.entry.parentID,
      tree.outline?.rows.contains(where: { $0.id == parent }) == true
    {
      selection = parent
    }
  }

  /// Reads the details of the selected row. A nil selection closes the inspector.
  private func read(_ selected: Int64?) {
    guard let selected, let row = tree.outline?.rows.first(where: { $0.id == selected }) else {
      hit = nil
      return
    }
    let source = source
    Task {
      let newHit = await model.browseHit(of: source, row.entry)
      // The user can select another row while this read runs.
      if selection == selected { hit = newHit }
    }
  }
}

/// One row of the outline.
///
/// The body must always be one view. If not, `List` makes the body of each row
/// at once. The pill draws inside the same body, so the row stays one view.
private struct EntryRow: View {
  let row: OutlineRows.Row
  let isHighlighted: Bool
  let toggle: () -> Void

  @Environment(\.theme) private var theme
  @State private var isHovering = false

  private var entry: Entry { row.entry }

  var body: some View {
    HStack {
      ZStack {
        if row.isLoading {
          ProgressView().controlSize(.mini)
        } else if entry.isFolder {
          Button(action: toggle) {
            Image(systemName: row.isOpen ? "chevron.down" : "chevron.right")
              .frame(width: 14, height: 14)
              .contentShape(Rectangle())
          }
          .buttonStyle(.plain)
          .accessibilityLabel(row.isOpen ? "Close \(entry.name)" : "Open \(entry.name)")
        }
      }
      .frame(width: 14)
      Label(entry.name, systemImage: entry.isFolder ? "folder" : "doc")
        .lineLimit(1).truncationMode(.middle)
        // The selected row draws over the selection wash. It needs the ink of
        // that wash; a system label would compute about 2.4:1.
        .foregroundStyle(isHighlighted ? theme.textOnSelection : theme.text)
      Spacer()
      if let modified = entry.modified {
        Text(modified, format: .dateTime.year().month().day())
          .foregroundStyle(theme.textSecondary)
      }
      Text(entry.size, format: .byteCount(style: .file))
        .foregroundStyle(theme.textSecondary).monospacedDigit()
        .frame(width: 90, alignment: .trailing)
    }
    .padding(.leading, CGFloat(row.depth) * 16)
    .padding(.vertical, 4)
    .background(pillBackground)
    .contentShape(Rectangle())
    .onHover { hovering in isHovering = isHighlighted ? false : hovering }
  }

  /// The pill fill. The selected row gets the selection wash and the border.
  @ViewBuilder
  private var pillBackground: some View {
    let shape = RoundedRectangle(cornerRadius: Theme.radiusRow)
    if isHighlighted {
      shape.fill(theme.selection)
      shape.strokeBorder(theme.panelBorder)
    } else if isHovering {
      // The unselected pill brightens on hover. It stays clear when idle.
      shape.fill(theme.panel.opacity(0.35))
      shape.strokeBorder(theme.panelBorder.opacity(0.4))
    } else {
      shape.fill(Color.clear)
    }
  }
}

/// Keeps one row clear and gives it the pill spacing over the blueprint grid.
private extension View {
  func treeRowInsets() -> some View {
    listRowInsets(EdgeInsets(top: 2, leading: 11, bottom: 2, trailing: 11))
      .listRowBackground(Color.clear)
      .listRowSeparator(.hidden)
  }
}
