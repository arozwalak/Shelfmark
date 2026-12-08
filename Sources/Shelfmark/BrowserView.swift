import AppKit
import ShelfmarkCore
import SwiftUI

/// The folder tree of the selected source, with the state of its scan.
struct BrowserView: View {
  let model: AppModel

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
          FolderOutline(model: model, sourceID: source.id)
            .id("\(source.id) \(source.lastScan?.timeIntervalSince1970 ?? 0)")
        } else {
          ContentUnavailableView {
            Label("Not Scanned", systemImage: "externaldrive.badge.questionmark")
          } actions: {
            Button("Scan") { model.scan(source) }
              .disabled(model.roots[source.id] == nil || !model.canScan(source.id))
          }
        }
      }
      .navigationTitle(source.name)
      .navigationSubtitle(model.roots[source.id]?.path ?? "Offline")
    } else {
      ContentUnavailableView(
        "No Source Selected", systemImage: "sidebar.left",
        description: Text("Add a disk, a network share or a folder, then scan it."))
    }
  }
}

private struct ScanStatusView: View {
  let model: AppModel
  let id: Int64

  var body: some View {
    HStack {
      ProgressView().controlSize(.small)
      VStack(alignment: .leading) {
        if let progress = model.progress[id] {
          Text(
            "\(progress.files.formatted()) files, \(progress.folders.formatted()) folders, \(progress.bytes.formatted(.byteCount(style: .file)))"
          )
          Text(progress.currentPath)
            .font(.caption).foregroundStyle(.secondary)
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

/// The folders that the user opened, and their items.
@MainActor @Observable
private final class FolderTree {
  private(set) var top: [Entry]?
  private(set) var didFail = false
  private var folders: [Int64: [Entry]] = [:]
  private var open: Set<Int64> = []

  private let model: AppModel
  private let sourceID: Int64

  init(model: AppModel, sourceID: Int64) {
    self.model = model
    self.sourceID = sourceID
  }

  func loadTop() async {
    top = await model.children(sourceID: sourceID, parentID: nil)
    didFail = top == nil
  }

  func isOpen(_ id: Int64) -> Bool { open.contains(id) }

  func items(_ id: Int64) -> [Entry]? { folders[id] }

  /// Opens or closes a folder. It reads the items of a folder when the folder first opens.
  func setOpen(_ isOpen: Bool, _ id: Int64) {
    guard isOpen else {
      open.remove(id)
      return
    }
    open.insert(id)
    guard folders[id] == nil else { return }
    Task {
      if let items = await model.children(sourceID: sourceID, parentID: id) {
        folders[id] = items
      } else {
        open.remove(id)
      }
    }
  }
}

private struct FolderOutline: View {
  @State private var tree: FolderTree

  init(model: AppModel, sourceID: Int64) {
    _tree = State(initialValue: FolderTree(model: model, sourceID: sourceID))
  }

  var body: some View {
    List {
      ForEach(tree.top ?? []) { entry in
        EntryRow(tree: tree, entry: entry)
      }
    }
    .overlay {
      if tree.didFail {
        ContentUnavailableView("Cannot Read the Catalog", systemImage: "exclamationmark.triangle")
      } else if let top = tree.top {
        if top.isEmpty { ContentUnavailableView("No Items", systemImage: "folder") }
      } else {
        ProgressView()
      }
    }
    .task { await tree.loadTop() }
  }
}

private struct EntryRow: View {
  let tree: FolderTree
  let entry: Entry

  var body: some View {
    if entry.isFolder {
      DisclosureGroup(
        isExpanded: Binding(
          get: { tree.isOpen(entry.id) }, set: { tree.setOpen($0, entry.id) })
      ) {
        if let items = tree.items(entry.id) {
          ForEach(items) { EntryRow(tree: tree, entry: $0) }
        } else {
          ProgressView().controlSize(.small)
        }
      } label: {
        label
      }
    } else {
      label
    }
  }

  private var label: some View {
    HStack {
      Label(entry.name, systemImage: entry.isFolder ? "folder" : "doc")
        .lineLimit(1).truncationMode(.middle)
      Spacer()
      if let modified = entry.modified {
        Text(modified, format: .dateTime.year().month().day())
          .foregroundStyle(.secondary)
      }
      Text(entry.size, format: .byteCount(style: .file))
        .foregroundStyle(.secondary).monospacedDigit()
        .frame(width: 90, alignment: .trailing)
    }
  }
}
