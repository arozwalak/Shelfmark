import AppKit
import ImageIO
import ShelfmarkCore
import SwiftUI

/// The details of one selected result.
struct InspectorView: View {
  let model: AppModel
  let hit: SearchHit?

  /// The smallest height of the preview tile. The design asks for 150 pt or more.
  private static let previewTileHeight = 150.0

  /// The visible height of the panel. The measured value is the read source.
  @State private var viewportHeight = 0.0

  @Environment(\.theme) private var theme

  var body: some View {
    if let hit {
      ScrollView {
        VStack(alignment: .leading, spacing: Theme.spacingL) {
          preview(hit.entry)
          header(hit)
          fields(hit)
          // The spacer flexes when the content is shorter than the visible
          // panel. The panel scrolls when the content is taller.
          Spacer(minLength: Theme.spacingL)
          revealButton(hit)
        }
        .padding(Theme.spacingL)
        .frame(maxWidth: .infinity, minHeight: viewportHeight, alignment: .topLeading)
      }
      // A ScrollView proposes no height to its content. The measured panel
      // height becomes the smallest content height. This lets the spacer
      // reach the bottom, so the Reveal button stays pinned there.
      .onGeometryChange(for: Double.self) { proxy in
        proxy.size.height
      } action: { height in
        viewportHeight = height
      }
    } else {
      ContentUnavailableView(
        "No Selection", systemImage: "cursorarrow.and.square.on.square.dashed",
        description: Text("Select a result to see its details."))
    }
  }

  /// The stored image of the entry, in the preview tile.
  /// It shows nothing when no preview is stored.
  ///
  /// The tile is at least 150 pt tall. The image keeps its own height inside it.
  @ViewBuilder
  private func preview(_ entry: Entry) -> some View {
    if let key = entry.previewKey {
      PreviewImageView(store: model.previews, key: key)
        .frame(minHeight: Self.previewTileHeight, alignment: .center)
        .background(previewTileShape)
    }
  }

  /// The tile fill: a panel gradient, an inner glow, and a 1 point border.
  private var previewTileShape: some View {
    RoundedRectangle(cornerRadius: Theme.radiusPanel)
      .fill(
        LinearGradient(
          colors: [theme.panel.opacity(0.7), theme.panel.opacity(0.35)],
          startPoint: .top, endPoint: .bottom))
      .overlay(
        RadialGradient(
          colors: [theme.glow.opacity(0.12), .clear],
          center: UnitPoint(x: 0.5, y: -0.1),
          startRadius: 0,
          endRadius: 240))
      .overlay(
        RoundedRectangle(cornerRadius: Theme.radiusPanel)
          .strokeBorder(theme.panelBorder))
  }

  private func header(_ hit: SearchHit) -> some View {
    HStack(alignment: .top, spacing: 6) {
      Image(systemName: hit.entry.isFolder ? "folder" : "doc")
        .foregroundStyle(.secondary)
      Text(hit.entry.name)
        .font(.title3)
        .lineLimit(3)
    }
  }

  private func fields(_ hit: SearchHit) -> some View {
    let isConnected = model.roots[hit.entry.sourceID] != nil
    return VStack(alignment: .leading, spacing: Theme.spacingS) {
      fieldRow("Kind") { Text(hit.entry.isFolder ? "Folder" : "File") }
      fieldRow("Size") { Text(hit.entry.size, format: .byteCount(style: .file)) }
      fieldRow("Type") { Text(hit.entry.typeGroup.rawValue.capitalized) }
      if !hit.entry.ext.isEmpty {
        fieldRow("Extension") { Text(hit.entry.ext) }
      }
      if let created = hit.entry.created {
        fieldRow("Created") {
          Text(created, format: .dateTime.year().month().day())
        }
      }
      if let modified = hit.entry.modified {
        fieldRow("Modified") {
          Text(modified, format: .dateTime.year().month().day())
        }
      }
      fieldRow("Source") {
        HStack(spacing: 4) {
          Text(hit.sourceName)
          ConnectivityMark(isConnected: isConnected)
        }
      }
      pathRow(hit)
    }
  }

  /// One bordered field row: the label on the left, the value on the right.
  private func fieldRow(_ name: String, @ViewBuilder value: () -> some View) -> some View {
    HStack {
      Text(name).foregroundStyle(theme.color(theme.palette.textSecondary))
      Spacer()
      value()
    }
    .padding(.horizontal, Theme.spacingM)
    .padding(.vertical, Theme.spacingS)
    .background(fieldRowShape)
  }

  /// The path block. It keeps the stacked layout because the path text can be long.
  private func pathRow(_ hit: SearchHit) -> some View {
    VStack(alignment: .leading, spacing: 2) {
      Text("Path")
        .font(.caption)
        .foregroundStyle(theme.color(theme.palette.textSecondary))
      Text("\(hit.sourceName)/\(hit.path)")
        .font(.caption)
        .foregroundStyle(theme.color(theme.palette.textSecondary))
        .textSelection(.enabled)
    }
    .padding(.horizontal, Theme.spacingM)
    .padding(.vertical, Theme.spacingS)
    .frame(maxWidth: .infinity, alignment: .leading)
    .background(fieldRowShape)
  }

  /// The row fill and its 1 point border. The tint blends with the panel behind.
  private var fieldRowShape: some View {
    RoundedRectangle(cornerRadius: Theme.radiusRow)
      .fill(theme.panel.opacity(0.35))
      .overlay(
        RoundedRectangle(cornerRadius: Theme.radiusRow)
          .strokeBorder(theme.panelBorder))
  }

  private func revealButton(_ hit: SearchHit) -> some View {
    let isConnected = model.roots[hit.entry.sourceID] != nil
    return Button {
      guard let url = model.revealURL(of: hit) else { return }
      // This selects the item. Finder is the only actor that changes anything.
      NSWorkspace.shared.activateFileViewerSelecting([url])
    } label: {
      // The gradient capsule matches the Scan Disk button of the sidebar.
      Label("Reveal in Finder", systemImage: "folder")
        .frame(maxWidth: .infinity)
        .padding(.vertical, Theme.spacingM)
        .background(RoundedRectangle(cornerRadius: Theme.radiusRow).fill(theme.accent))
        .foregroundStyle(theme.color(theme.palette.textOnAccent))
    }
    .buttonStyle(.plain)
    // The gate is the roots only. A stat of a stale share must not run on the main thread.
    .disabled(!isConnected)
    .opacity(isConnected ? 1 : 0.45)
    .help(isConnected ? "Opens Finder and selects the item." : "The source is offline.")
  }
}

/// The stored preview of one entry. It loads the image file away from the main thread.
/// It shows a progress view while it loads. It shows nothing when the file is absent.
struct PreviewImageView: View {
  let store: any PreviewStore
  let key: String

  private enum Load {
    case empty, ready(CGImage), absent
  }

  @State private var load: Load = .empty

  var body: some View {
    Group {
      switch load {
      case .empty:
        ProgressView().controlSize(.small)
          .frame(maxWidth: .infinity, maxHeight: 160, alignment: .center)
      case .ready(let image):
        Image(decorative: image, scale: 1)
          .resizable()
          .aspectRatio(contentMode: .fit)
          .frame(maxWidth: .infinity, maxHeight: 160, alignment: .top)
          .accessibilityLabel("Preview")
      case .absent:
        EmptyView()
      }
    }
    .task(id: key) {
      let url = store.url(for: key)
      load = .empty
      let image = await Task.detached(priority: .userInitiated) {
        Self.image(at: url)
      }.value
      load = image.map(Load.ready) ?? .absent
    }
  }

  nonisolated private static func image(at url: URL) -> CGImage? {
    guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
    return CGImageSourceCreateImageAtIndex(source, 0, nil)
  }
}
