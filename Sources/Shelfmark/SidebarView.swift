import ShelfmarkCore
import SwiftUI
import UniformTypeIdentifiers

/// The list of sources, with the actions for them.
struct SidebarView: View {
  @Bindable var model: AppModel
  @State private var isAdding = false
  @State private var sourceToRemove: Source?

  var body: some View {
    List(selection: $model.selectedID) {
      Section("Sources") {
        ForEach(model.sources) { source in
          SourceRow(model: model, source: source)
            .contextMenu { actions(for: source) }
        }
      }
    }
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
      case .success(let url): model.addSource(url)
      case .failure(let error): model.show(error, "Shelfmark cannot add the source")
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

/// One source with its connected or offline mark.
private struct SourceRow: View {
  let model: AppModel
  let source: Source

  private var isConnected: Bool { model.roots[source.id] != nil }

  var body: some View {
    HStack {
      Label {
        VStack(alignment: .leading) {
          Text(source.name).lineLimit(1)
          Text(status).font(.caption).foregroundStyle(.secondary)
        }
      } icon: {
        Image(systemName: icon)
      }
      Spacer()
      if model.isScanning(source.id) || model.removing.contains(source.id) {
        ProgressView().controlSize(.small)
      }
      Image(systemName: isConnected ? "circle.fill" : "circle")
        .imageScale(.small)
        .foregroundStyle(isConnected ? Color.green : Color.secondary)
        .help(isConnected ? "Connected" : "Offline")
        .accessibilityLabel(isConnected ? "Connected" : "Offline")
    }
  }

  private var icon: String {
    switch source.kind {
    case .disk: "externaldrive"
    case .networkShare: "network"
    case .folder: "folder"
    }
  }

  private var status: String {
    if model.removing.contains(source.id) { return "Removing…" }
    if model.isScanning(source.id) {
      guard let progress = model.progress[source.id] else { return "Scanning…" }
      return "Scanning: \(progress.files.formatted()) files"
    }
    let scanned =
      source.lastScan.map { "Scanned \($0.formatted(date: .abbreviated, time: .shortened))" }
      ?? "Not scanned"
    return isConnected ? scanned : "Offline · \(scanned)"
  }
}
