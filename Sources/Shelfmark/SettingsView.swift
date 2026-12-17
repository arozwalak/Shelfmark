import AppKit
import ShelfmarkCore
import SwiftUI
import UniformTypeIdentifiers

/// The app settings: the previews of the sources, the space they use, and the catalog.
struct SettingsView: View {
  let model: AppModel
  @AppStorage(ThemeKind.storageKey) private var themeKind: ThemeKind = .dark
  @State private var selectedSourceID: Int64?

  /// The theme of this scene. The app pins the scheme of this window.
  private var theme: Theme {
    Theme(palette: themeKind == .dark ? Palettes.dark : Palettes.light)
  }
  /// The text of the exclude editor. One exclude is one line.
  @State private var excludesText = ""
  @State private var totalBytes: Int64?
  /// The folder that the move panel picked, in front of the confirmation.
  @State private var moveTarget: URL?
  @State private var isPickingTarget = false
  /// True from the confirmed move until the move took the scope of the target
  /// over. The move flow ends that scope itself.
  @State private var moveConfirmed = false

  var body: some View {
    Form {
      Picker("Theme", selection: $themeKind) {
        Text("Dark").tag(ThemeKind.dark)
        Text("Light").tag(ThemeKind.light)
      }
      .pickerStyle(.segmented)
      LabeledContent("Preview Files") {
        Text(
          totalBytes.map { $0.formatted(.byteCount(style: .file)) } ?? "…"
        ).monospacedDigit()
      }
      if model.sources.isEmpty {
        ContentUnavailableView(
          "No Sources", systemImage: "externaldrive.badge.plus",
          description: Text("Add a source in the main window."))
          .background(BlueprintBackground())
      } else {
        Picker("Source", selection: $selectedSourceID) {
          ForEach(model.sources) { source in
            Text(source.name).tag(Optional(source.id))
          }
        }
        if let source = selectedSource {
          previewsToggle(source)
          hiddenToggle(source)
          excludesEditor(source)
        }
      }
      Section("Catalog Location") {
        LabeledContent("Location") {
          Text(model.catalogLocation.path)
            .font(.caption.monospaced())
            .lineLimit(2).truncationMode(.middle)
            .textSelection(.enabled)
        }
        HStack {
          Button("Move Catalog…") { isPickingTarget = true }
            .disabled(model.isBusy)
          Spacer()
          Button("Export Database…") { exportDatabase() }
            .disabled(model.isBusy)
        }
        Text(
          "The move needs an empty folder on this Mac. After the move, Shelfmark quits. Open it again to use the new location."
        ).font(.caption).foregroundStyle(theme.textSecondary)
      }
    }
    .formStyle(.grouped)
    .frame(width: 420, height: 440)
    // The theme reaches the scene root here. Child views, such as the
    // backdrop of the empty state, read it from the environment.
    .environment(\.theme, theme)
    .onChange(of: selectedSourceID, initial: true) { loadExcludes() }
    .task { totalBytes = await model.totalPreviewBytes() }
    .fileImporter(
      isPresented: $isPickingTarget, allowedContentTypes: [.folder]
    ) { result in
      guard case .success(let url) = result else { return }
      // The pick grants the folder for one call. The scope starts here. The
      // confirmed move consumes it, and a cancelled confirmation ends it.
      guard model.beginScope(at: url, action: "Shelfmark cannot move the catalog") else {
        return
      }
      moveTarget = url
    }
    .confirmationDialog(
      "Move the Catalog?", isPresented: Binding(
        get: { moveTarget != nil },
        set: { present in
          guard !present else { return }
          // A confirmed move ends the scope in the move flow. A dismissal
          // without a move, for example the cancel, ends the scope here.
          if !moveConfirmed, let target = moveTarget { model.endScope(at: target) }
          moveConfirmed = false
          moveTarget = nil
        }),
      titleVisibility: .visible, presenting: moveTarget
    ) { target in
      Button("Move and Quit") {
        self.moveTarget = nil
        moveConfirmed = model.moveCatalog(to: target)
      }
      Button("Cancel", role: .cancel) {}
    } message: { target in
      Text(
        "Shelfmark copies the catalog and the previews to “\(target.path)”, removes the old files, and quits. Open Shelfmark again after the move.")
    }
    .alert(
      "The Catalog Moved",
      isPresented: Binding(
        get: { model.awaitingRelaunch }, set: { _ in })
    ) {
      Button("Quit Shelfmark") { NSApp.terminate(nil) }
    } message: {
      Text(
        "Shelfmark closed the catalog database. Open Shelfmark again. It uses the catalog at the new location.")
    }
    .alert(
      "Shelfmark",
      isPresented: Binding(
        get: { !model.errors.isEmpty }, set: { if !$0 { model.dismissError() } }),
      presenting: model.errors.first
    ) { _ in
      Button("OK") {}
    } message: {
      Text($0)
    }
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

  /// The toggle of the hidden-file skip of one source. A copy goes through one update.
  private func hiddenToggle(_ source: Source) -> some View {
    Toggle(
      "Skip Hidden Items",
      isOn: Binding(
        get: { source.skipHidden },
        set: { hidden in
          var copy = source
          copy.skipHidden = hidden
          model.update(copy)
        }))
  }

  private func excludesEditor(_ source: Source) -> some View {
    VStack(alignment: .leading, spacing: 6) {
      Text("Excluded Folders").foregroundStyle(theme.textSecondary)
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
        "One exclude per line. A line is a folder name at any depth, or a path from the source root that starts with “/”. A line with `*` or `?` is a wildcard: `.*` skips hidden items, `*.tmp` skips those extensions, and a leading `/` anchors the pattern at the source root. The next scan uses the list."
      ).font(.caption).foregroundStyle(theme.textSecondary)
    }
  }

  /// Asks for the file of the export, and starts the export.
  private func exportDatabase() {
    let panel = NSSavePanel()
    panel.nameFieldStringValue = "catalog.sqlite"
    panel.allowedContentTypes = [UTType(filenameExtension: "sqlite") ?? .data]
    guard panel.runModal() == .OK, let url = panel.url else { return }
    // The save panel grants the file for one call. The scope starts here, and
    // the export ends it when the copy is over.
    guard model.beginScope(at: url, action: "Shelfmark cannot export the catalog") else {
      return
    }
    model.exportCatalog(to: url)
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
