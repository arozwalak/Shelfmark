import AppKit
import ImageIO
import ShelfmarkCore
import SwiftUI

/// The details of one selected result.
struct InspectorView: View {
  let model: AppModel
  let hit: SearchHit?

  var body: some View {
    if let hit {
      ScrollView {
        VStack(alignment: .leading, spacing: 12) {
          preview(hit.entry)
          header(hit)
          fields(hit)
          revealButton(hit)
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
      }
    } else {
      ContentUnavailableView(
        "No Selection", systemImage: "cursorarrow.and.square.on.square.dashed",
        description: Text("Select a result to see its details."))
    }
  }

  /// The stored image of the entry. It shows nothing when no preview is stored.
  @ViewBuilder
  private func preview(_ entry: Entry) -> some View {
    if let key = entry.previewKey {
      PreviewImageView(store: model.previews, key: key)
    }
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
    return VStack(alignment: .leading, spacing: 6) {
      LabeledContent("Kind") { Text(hit.entry.isFolder ? "Folder" : "File") }
      LabeledContent("Size") { Text(hit.entry.size, format: .byteCount(style: .file)) }
      LabeledContent("Type") { Text(hit.entry.typeGroup.rawValue.capitalized) }
      if !hit.entry.ext.isEmpty {
        LabeledContent("Extension") { Text(hit.entry.ext) }
      }
      if let created = hit.entry.created {
        LabeledContent("Created") {
          Text(created, format: .dateTime.year().month().day())
        }
      }
      if let modified = hit.entry.modified {
        LabeledContent("Modified") {
          Text(modified, format: .dateTime.year().month().day())
        }
      }
      LabeledContent("Source") {
        HStack(spacing: 4) {
          Text(hit.sourceName)
          ConnectivityMark(isConnected: isConnected)
        }
      }
      VStack(alignment: .leading, spacing: 2) {
        Text("Path").font(.caption).foregroundStyle(.secondary)
        Text("\(hit.sourceName)/\(hit.path)")
          .font(.caption)
          .foregroundStyle(.secondary)
          .textSelection(.enabled)
      }
    }
  }

  private func revealButton(_ hit: SearchHit) -> some View {
    let isConnected = model.roots[hit.entry.sourceID] != nil
    return Button {
      guard let url = model.revealURL(of: hit) else { return }
      // This selects the item. Finder is the only actor that changes anything.
      NSWorkspace.shared.activateFileViewerSelecting([url])
    } label: {
      Label("Reveal in Finder", systemImage: "folder")
    }
    // The gate is the roots only. A stat of a stale share must not run on the main thread.
    .disabled(!isConnected)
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
