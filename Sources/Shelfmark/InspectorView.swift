import AppKit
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
