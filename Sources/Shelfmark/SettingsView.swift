import ShelfmarkCore
import SwiftUI

/// The app settings: the previews of the sources and the space they use.
struct SettingsView: View {
  let model: AppModel
  @State private var selectedSourceID: Int64?
  /// The text of the exclude editor. One exclude is one line.
  @State private var excludesText = ""
  @State private var totalBytes: Int64?

  var body: some View {
    Form {
      LabeledContent("Preview Files") {
        Text(
          totalBytes.map { $0.formatted(.byteCount(style: .file)) } ?? "…"
        ).monospacedDigit()
      }
      if model.sources.isEmpty {
        ContentUnavailableView(
          "No Sources", systemImage: "externaldrive.badge.plus",
          description: Text("Add a source in the main window."))
      } else {
        Picker("Source", selection: $selectedSourceID) {
          ForEach(model.sources) { source in
            Text(source.name).tag(Optional(source.id))
          }
        }
        if let source = selectedSource {
          previewsToggle(source)
          excludesEditor(source)
        }
      }
    }
    .formStyle(.grouped)
    .frame(width: 420, height: 300)
    .onChange(of: selectedSourceID, initial: true) { loadExcludes() }
    .task { totalBytes = await model.totalPreviewBytes() }
  }

  private var selectedSource: Source? {
    model.sources.first { $0.id == selectedSourceID }
  }

  private func previewsToggle(_ source: Source) -> some View {
    Toggle(
      "Make Previews",
      isOn: Binding(
        get: { source.previewsEnabled },
        set: { enabled in
          var copy = source
          copy.previewsEnabled = enabled
          model.update(copy)
        }))
  }

  private func excludesEditor(_ source: Source) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("Excluded Folders").foregroundStyle(.secondary)
      TextEditor(text: $excludesText)
        .font(.body.monospaced())
        .scrollContentBackground(.hidden)
        .frame(minHeight: 80)
      HStack {
        Button("Save Excludes") { saveExcludes(of: source) }
          .disabled(!excludesChanged(source))
        Spacer()
      }
      Text(
        "One exclude per line. A line is a folder name at any depth, or a path from the source root that starts with “/”. The next scan uses the list."
      ).font(.caption).foregroundStyle(.secondary)
    }
  }

  /// The saved excludes. The editor shows these lines when the user opens the source.
  private func loadExcludes() {
    excludesText = selectedSource?.excludes.joined(separator: "\n") ?? ""
  }

  private func excludesChanged(_ source: Source) -> Bool {
    parsedExcludes != source.excludes
  }

  /// The excludes of the editor text. A line is one exclude. Empty lines go away.
  private var parsedExcludes: [String] {
    excludesText.split(separator: "\n").map {
      String($0).trimmingCharacters(in: .whitespaces)
    }.filter { !$0.isEmpty }
  }

  private func saveExcludes(of source: Source) {
    var copy = source
    copy.excludes = parsedExcludes
    model.update(copy)
  }
}
