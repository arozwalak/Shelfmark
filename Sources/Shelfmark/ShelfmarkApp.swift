import AppKit
import Combine
import ShelfmarkCore
import SwiftUI

@main
struct ShelfmarkApp: App {
  // The Settings scene is a separate window. This stored choice pins its
  // scheme too, so both windows render the same theme appearance.
  @AppStorage(ThemeKind.storageKey) private var themeKind: ThemeKind = .dark
  @State private var model: AppModel?
  @State private var failure: String?

  var body: some Scene {
    Window("Shelfmark", id: "main") {
      StartView(model: $model, failure: $failure)
    }
    Settings {
      Group {
        if let model {
          SettingsView(model: model)
        } else {
          ProgressView("Opening the catalog…")
        }
      }
      .frame(width: 440, height: 480)
      // The scheme is pinned here, at the window root. SettingsView does not
      // need to pin it again.
      .preferredColorScheme(themeKind == .dark ? .dark : .light)
    }
  }
}

/// Builds the app and shows the main view, or the cause of a failure.
private struct StartView: View {
  @Binding var model: AppModel?
  @Binding var failure: String?

  var body: some View {
    Group {
      if let model {
        MainView(model: model)
      } else if let failure {
        ContentUnavailableView(
          "Shelfmark Cannot Open the Catalog", systemImage: "exclamationmark.triangle",
          description: Text(failure))
          .background(BlueprintBackground())
      } else {
        ProgressView("Opening the catalog…")
      }
    }
    .frame(minWidth: 720, minHeight: 420)
    .task {
      guard model == nil else { return }
      do {
        model = try await Self.makeModel()
      } catch {
        failure = String(describing: error)
      }
    }
  }

  /// The composition root. Only this function makes the concrete types of the core.
  private static func makeModel() async throws -> AppModel {
    // The move of the catalog sets the location. Without it, the catalog uses the default.
    let dataFolder = UserDefaults.standard.string(forKey: "catalogFolder").map {
      URL(filePath: $0, directoryHint: .isDirectory)
    } ?? URL.applicationSupportDirectory.appending(path: "Shelfmark", directoryHint: .isDirectory)
    // The catalog can remove much old data when it opens. Do not do this on the main thread.
    let catalog = try await Task.detached {
      try FileManager.default.createDirectory(at: dataFolder, withIntermediateDirectories: true)
      return try SQLiteCatalog(databaseURL: dataFolder.appending(path: "catalog.sqlite"))
    }.value
    let previews = FolderPreviewStore(
      folder: dataFolder.appending(path: "previews", directoryHint: .isDirectory))
    return AppModel(
      registry: catalog,
      browser: catalog,
      search: catalog,
      duplicates: catalog,
      hasher: SHA256FullHasher(),
      scanner: SourceScanner(
        walker: FileSystemWalker(), writer: catalog,
        enrichers: [
          FingerprintEnricher(SampleFingerprinter()),
          PreviewEnricher(maker: ImageIOPreviewMaker(), store: previews),
        ]),
      identifier: SourceIdentifier(volumes: SystemVolumeProvider()),
      volumes: SystemVolumeProvider(),
      scope: SecurityScope(),
      exporter: catalog,
      closer: catalog,
      saveLocation: { url in
        UserDefaults.standard.set(url.path, forKey: "catalogFolder")
      },
      dataFolder: dataFolder, previews: previews)
  }
}

private struct MainView: View {
  @Bindable var model: AppModel
  @AppStorage(ThemeKind.storageKey) private var themeKind: ThemeKind = .dark
  @State private var search = SearchModel()
  @State private var duplicates = DuplicatesModel()
  @State private var quickLook = QuickLookPanel()

  /// The theme of this view. The view sets it for its children and styles itself.
  private var theme: Theme {
    Theme(palette: themeKind == .dark ? Palettes.dark : Palettes.light)
  }

  private static var volumeEvents: some Publisher<Notification, Never> {
    let center = NSWorkspace.shared.notificationCenter
    return center.publisher(for: NSWorkspace.didMountNotification)
      .merge(
        with: center.publisher(for: NSWorkspace.didUnmountNotification),
        center.publisher(for: NSWorkspace.didRenameVolumeNotification))
  }

  var body: some View {
    NavigationSplitView {
      SidebarView(model: model)
    } detail: {
      Group {
        switch model.screen {
        case .browse: BrowserView(model: model, quickLook: quickLook)
        case .search: SearchView(model: model, search: search, quickLook: quickLook)
        case .duplicates: DuplicatesView(model: model, duplicates: duplicates)
        }
      }
      .alert(
        "Is this the correct disk?",
        isPresented: Binding(
          get: { model.pendingScan != nil }, set: { if !$0 { model.pendingScan = nil } }),
        presenting: model.pendingScan
      ) { pending in
        Button("Scan") { model.confirmScan(pending) }
        Button("Cancel", role: .cancel) {}
      } message: { pending in
        Text(
          "This volume has no unique identifier. “\(pending.source.name)” matches \(pending.root.path) by name and capacity only. A scan replaces the catalog data of this source."
        )
      }
    }
    .toolbar {
      Picker("Screen", selection: $model.screen) {
        Text("Browse").tag(Screen.browse)
        Text("Search").tag(Screen.search)
        Text("Duplicates").tag(Screen.duplicates)
      }
      .pickerStyle(.segmented)
      .background(
        theme.panel.opacity(0.5), in: RoundedRectangle(cornerRadius: Theme.radiusRow))
      .overlay(
        RoundedRectangle(cornerRadius: Theme.radiusRow)
          .strokeBorder(theme.panelBorder.opacity(0.5)))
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
    .task { await model.refresh() }
    // A volume event can change which sources are connected.
    .onReceive(Self.volumeEvents) { _ in refresh() }
    // A user can remove a source folder in a different app.
    .onReceive(
      NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)
    ) { _ in
      refresh()
    }
    // The theme choice changes live. Every view reads the theme from the environment.
    .environment(\.theme, theme)
    // The system colors follow the theme. Without the pin, a system-dynamic
    // label can render the wrong appearance over a themed canvas.
    .preferredColorScheme(themeKind == .dark ? .dark : .light)
  }

  private func refresh() {
    Task { await model.refresh() }
  }
}
