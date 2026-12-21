import ShelfmarkCore
import SwiftUI
import UniformTypeIdentifiers

/// The item of the sidebar that the user selects.
enum SidebarItem: Hashable {
  case source(Int64)
  case duplicates
}

/// The list of sources, with the actions for them.
struct SidebarView: View {
  @Bindable var model: AppModel
  /// The stored width of the sidebar. The grip clamps the stored value.
  @AppStorage(PanelWidths.sidebarKey) private var sidebarWidth =
    Double(PanelWidths.sidebarDefault)
  @Environment(\.theme) private var theme
  @State private var isAdding = false
  @State private var sourceToRemove: Source?
  /// The stale source that the reconnect picker serves.
  @State private var reconnectTarget: Source?
  @State private var showsExcludes = false
  /// The cached size of all preview files. The sidebar loads it once per view.
  @State private var previewTotal: Int64?

  var body: some View {
    VStack(spacing: 0) {
      wordmark
        .padding(.horizontal, Theme.spacingL)
        .padding(.top, Theme.spacingL)
      // The List keeps the native selection, the arrow-key navigation, and the
      // type-select. The rows carry the pill visuals only.
      List(selection: selection) {
        Section {
          ForEach(model.sources) { source in
            SourcePill(
              model: model, source: source, isSelected: isSelected(source),
              onReconnect: { reconnectTarget = source })
              .tag(SidebarItem.source(source.id))
              .contextMenu { actions(for: source) }
              .pillRowInsets()
          }
        } header: {
          Text("Sources")
            .font(.caption)
            .foregroundStyle(theme.textSecondary)
        }
        Section {
          SourcePill(model: model, source: nil, isSelected: model.screen == .duplicates)
            .tag(SidebarItem.duplicates)
            .pillRowInsets()
        }
      }
      // Plain style: the sidebar style paints its own accent selection, which no
      // tint can remove. The pill rows carry the whole visual themselves.
      .listStyle(.plain)
      .scrollContentBackground(.hidden)
      // The accent tint would paint the stock selection highlight behind the pill.
      // The pill carries its own wash, so the row must stay clear.
      .tint(.clear)
      footerChips
      scanDiskButton
    }
    // The grip rides the trailing border of the leading sidebar. Drag right
    // grows the width.
    .overlay(alignment: .trailing) { panelGrip }
    // The fixed column width follows the stored value, so the native splitter
    // has no drag of its own. The grip owns the sizing: it persists each drag
    // change against this value, and double-click resets it to the default.
    .navigationSplitViewColumnWidth(CGFloat(sidebarWidth))
    .background(BlueprintBackground())
    .toolbar {
      Button("Add Source", systemImage: "plus") { isAdding = true }
      SettingsLink {
        Label("Settings", systemImage: "gearshape")
      }
      if let source = model.selectedSource {
        Menu("Source Actions", systemImage: "ellipsis.circle") { actions(for: source) }
      }
    }
    .fileImporter(isPresented: $isAdding, allowedContentTypes: [.folder]) { result in
      switch result {
      case .success(let url): model.addSource(fromImported: url)
      case .failure(let error): model.show(error, "Shelfmark cannot add the source")
      }
    }
    // The reconnect picker serves the stale source only. It is the same folder
    // picker that Add Source opens.
    .fileImporter(
      isPresented: Binding(
        get: { reconnectTarget != nil },
        set: { if !$0 { reconnectTarget = nil } }),
      allowedContentTypes: [.folder]
    ) { result in
      switch result {
      case .success(let url):
        if let target = reconnectTarget { model.reconnect(target, fromImported: url) }
      case .failure(let error):
        model.show(error, "Shelfmark cannot reconnect the source")
      }
    }
    .confirmationDialog(
      "Remove “\(sourceToRemove?.name ?? "")” from the catalog?",
      isPresented: Binding(
        get: { sourceToRemove != nil }, set: { if !$0 { sourceToRemove = nil } }),
      presenting: sourceToRemove
    ) { source in
      Button("Remove", role: .destructive) { model.removeSource(source) }
    } message: { _ in
      Text("This removes catalog data only. Shelfmark does not change the files of the source.")
    }
    .sheet(isPresented: $showsExcludes) {
      ExcludeEditorView(model: model)
    }
    .task { previewTotal = await model.totalPreviewBytes() }
  }

  /// The wordmark in the accent gradient. The gradient text is for the wordmark only.
  private var wordmark: some View {
    Text("Shelfmark")
      .font(.system(size: 17, weight: .bold))
      .foregroundStyle(theme.accent)
  }

  /// The width grip of the sidebar. It drives the stored width live.
  private var panelGrip: some View {
    PanelGrip(
      width: sidebarWidthBinding,
      min: PanelWidths.sidebarMin,
      max: PanelWidths.sidebarMax,
      default: PanelWidths.sidebarDefault,
      direction: .leading)
  }

  /// Bridges the stored Double width to the CGFloat binding that the grip drives.
  private var sidebarWidthBinding: Binding<CGFloat> {
    Binding(
      get: { CGFloat(sidebarWidth) },
      set: { sidebarWidth = Double($0) })
  }

  /// Joins the sidebar selection with the selected source and the duplicates screen.
  private var selection: Binding<SidebarItem?> {
    Binding(
      get: {
        if model.screen == .duplicates { return .duplicates }
        return model.selectedID.map { SidebarItem.source($0) }
      },
      set: { item in
        switch item {
        case .some(.duplicates):
          model.screen = .duplicates
        case .some(.source(let id)):
          model.selectedID = id
          if model.screen == .duplicates { model.screen = .browse }
        case .none:
          model.selectedID = nil
        }
      })
  }

  /// Says whether the pill of one source is the selected pill.
  private func isSelected(_ source: Source) -> Bool {
    model.screen != .duplicates && model.selectedID == source.id
  }

  /// The two action chips under the source list.
  private var footerChips: some View {
    HStack(spacing: Theme.spacingM) {
      Chip {
        Text("Previews: \(previewTotal.map { $0.formatted(.byteCount(style: .file)) } ?? "…")")
      }
      Button {
        showsExcludes = true
      } label: {
        Chip {
          Text("Excludes…")
        }
      }
      .buttonStyle(.plain)
      .disabled(model.selectedSource == nil)
      .opacity(model.selectedSource == nil ? 0.45 : 1)
    }
    .padding(.horizontal, Theme.spacingL)
    .padding(.bottom, Theme.spacingS)
    .frame(maxWidth: .infinity, alignment: .leading)
  }

  /// The gradient scan button at the sidebar bottom. It scans the selected source.
  @ViewBuilder
  private var scanDiskButton: some View {
    if let source = model.selectedSource {
      let gated = model.roots[source.id] == nil || !model.canScan(source.id)
      Button {
        model.scan(source)
      } label: {
        // The accent gradient ink keeps AA over the wash: accentBottom is 4.96:1.
        Label("Scan Disk", systemImage: "arrow.clockwise")
          .frame(maxWidth: .infinity)
          .padding(.vertical, Theme.spacingM)
          .background(RoundedRectangle(cornerRadius: Theme.radiusRow).fill(theme.accent))
          .foregroundStyle(theme.textOnAccent)
      }
      .buttonStyle(.plain)
      .disabled(gated)
      .opacity(gated ? 0.45 : 1)
    }
  }

  @ViewBuilder
  private func actions(for source: Source) -> some View {
    if model.isScanning(source.id) {
      Button("Cancel Scan", systemImage: "stop.circle") { model.cancelScan(source.id) }
    } else {
      Button("Scan", systemImage: "arrow.clockwise") { model.scan(source) }
        .disabled(model.roots[source.id] == nil || !model.canScan(source.id))
    }
    Button("Remove…", systemImage: "trash", role: .destructive) { sourceToRemove = source }
      .disabled(model.removing.contains(source.id))
  }
}

/// One footer chip: a small panel pill with a caption label.
private struct Chip<Label: View>: View {
  @ViewBuilder let label: Label
  @Environment(\.theme) private var theme

  var body: some View {
    label
      .font(.system(size: 11))
      .foregroundStyle(theme.textSecondary)
      .padding(.horizontal, Theme.spacingM)
      .padding(.vertical, Theme.spacingS + 2)
      .background(
        RoundedRectangle(cornerRadius: Theme.radiusRow)
          .fill(theme.panel.opacity(0.5)))
      .overlay(
        RoundedRectangle(cornerRadius: Theme.radiusRow)
          .strokeBorder(theme.panelBorder.opacity(0.6)))
  }
}

/// Keeps one row clear and lets the pill fill the full row width of the sidebar.
private extension View {
  func pillRowInsets() -> some View {
    listRowInsets(EdgeInsets(top: 2, leading: 0, bottom: 2, trailing: 0))
      .listRowBackground(Color.clear)
      .listRowSeparator(.hidden)
  }
}

/// One pill row: a source or the Duplicates entry.
///
/// The List owns the selection and the keyboard navigation. The row draws the
/// pill visuals: the disk glyph, the name, the status, the connection badge.
private struct SourcePill: View {
  let model: AppModel
  let source: Source?
  let isSelected: Bool
  /// Runs when the user opens the reconnect picker for a stale source.
  var onReconnect: (() -> Void)?

  @Environment(\.theme) private var theme
  @State private var isHovering = false

  var body: some View {
    HStack(spacing: Theme.spacingM) {
      Image(systemName: icon)
        .foregroundStyle(theme.textSecondary)
      if let source {
        VStack(alignment: .leading) {
          // The selected pill draws over the selection wash. It needs the ink
          // of that wash; a system label would compute about 2.4:1.
          Text(source.name)
            .lineLimit(1).font(.system(size: 13.5))
            .foregroundStyle(isSelected ? theme.textOnSelection : theme.text)
          Text(status(of: source)).font(.caption).foregroundStyle(
            theme.textSecondary)
        }
        Spacer()
        if model.isScanning(source.id) || model.removing.contains(source.id) {
          ProgressView()
            .controlSize(.small)
            .tint(theme.thumbHover)
        }
        if model.needsGrant(source), let onReconnect {
          // A stale bookmark is not plain offline: the row offers the re-pick.
          Button(action: onReconnect) {
            capsule("Reconnect")
          }
          .buttonStyle(.plain)
          .help("Access was lost. Pick the folder again.")
          .accessibilityLabel("Reconnect")
        } else {
          badge(of: source)
        }
      } else {
        Text("Duplicates")
          .font(.system(size: 13.5))
          .foregroundStyle(model.screen == .duplicates ? theme.textOnSelection : theme.text)
        Spacer()
      }
    }
    // The pill pads itself inside the full-width row.
    .padding(.horizontal, Theme.spacingL + Theme.spacingM + 1)
    .padding(.vertical, 9)
    .background(pillBackground)
    .contentShape(Rectangle())
    .onHover { hovering in isHovering = hovering }
  }

  /// The pill fill. The selected pill gets the selection wash and the border.
  @ViewBuilder
  private var pillBackground: some View {
    let shape = RoundedRectangle(cornerRadius: Theme.radiusRow)
    if isSelected {
      shape.fill(theme.selection)
      shape.strokeBorder(theme.panelBorder)
    } else {
      // The unselected pill dims when idle and brightens a little on hover.
      shape.fill(theme.panel.opacity(isHovering ? 0.55 : 0.35))
      shape.strokeBorder(theme.panelBorder.opacity(0.4))
    }
  }

  /// The rounded Online or Offline mark with the thumb tint.
  private func badge(of source: Source) -> some View {
    let connected = model.roots[source.id] != nil
    return capsule(connected ? "Online" : "Offline")
      .help(connected ? "Connected" : "Offline")
      .accessibilityLabel(connected ? "Connected" : "Offline")
  }

  /// The shared capsule shape of the status marks: the thumb tint at 30 percent.
  private func capsule(_ text: String) -> some View {
    Text(text)
      .font(.system(size: 9, weight: .semibold))
      .padding(.horizontal, 5)
      .padding(.vertical, 2)
      .background(Capsule().fill(theme.thumb.opacity(0.30)))
      .foregroundStyle(theme.text)
  }

  private var icon: String {
    guard let source else { return "square.on.square" }
    switch source.kind {
    case .disk: return "externaldrive"
    case .networkShare: return "network"
    case .folder: return "folder"
    }
  }

  /// The status line. It keeps the scan progress and the remove state.
  private func status(of source: Source) -> String {
    if model.removing.contains(source.id) { return "Removing…" }
    if model.isScanning(source.id) {
      guard let progress = model.progress[source.id] else { return "Scanning…" }
      return "Scanning: \(progress.files.formatted()) files"
    }
    let connected = model.roots[source.id] != nil
    let scanned =
      source.lastScan.map { "Scanned \($0.formatted(date: .abbreviated, time: .shortened))" }
      ?? "Not scanned"
    return connected ? scanned : "Offline · \(scanned)"
  }
}

/// The exclude editor for the selected source. It saves through `model.update`.
private struct ExcludeEditorView: View {
  let model: AppModel
  @Environment(\.theme) private var theme
  @Environment(\.dismiss) private var dismiss
  /// The text of the exclude editor. One exclude is one line.
  @State private var excludesText = ""

  private var source: Source? { model.selectedSource }

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.spacingM) {
      Text("Excluded Folders")
        .font(.headline)
        .foregroundStyle(theme.text)
      Text(
        "One exclude per line. A line is a folder name at any depth, or a path from the source root that starts with “/”. A line with `*` or `?` is a wildcard: `.*` skips hidden items, `*.tmp` skips those extensions, and a leading `/` anchors the pattern at the source root. The next scan uses the list."
      ).font(.caption).foregroundStyle(theme.textSecondary)
      TextEditor(text: $excludesText)
        .font(.body.monospaced())
        .scrollContentBackground(.hidden)
        .frame(minHeight: 120)
      Toggle(
        "Skip Hidden Items",
        isOn: Binding(
          get: { source?.skipHidden ?? false },
          set: { hidden in
            guard let current = source else { return }
            var copy = current
            copy.skipHidden = hidden
            model.update(copy)
          }))
      HStack {
        Button("Save Excludes") { save() }
          .disabled(!excludesChanged)
        Spacer()
        Button("Done") { dismiss() }
      }
    }
    .padding(Theme.spacingXXL)
    .frame(width: 380)
    .background(theme.canvas)
    .onAppear { loadExcludes() }
  }

  /// The saved excludes. The editor shows these lines when the sheet opens.
  private func loadExcludes() {
    excludesText = source?.excludes.joined(separator: "\n") ?? ""
  }

  private var excludesChanged: Bool {
    guard let source else { return false }
    return parsedExcludes != source.excludes
  }

  /// The excludes of the editor text. A line is one exclude. Empty lines go away.
  private var parsedExcludes: [String] {
    excludesText.split(separator: "\n").map {
      String($0).trimmingCharacters(in: .whitespaces)
    }.filter { !$0.isEmpty }
  }

  private func save() {
    guard let source else { return }
    var copy = source
    copy.excludes = parsedExcludes
    excludesText = copy.excludes.joined(separator: "\n")
    model.update(copy)
  }
}
