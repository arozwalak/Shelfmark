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
///
/// The first launch of a store build needs one decision: the user points the
/// app at an existing catalog, or the app starts with a fresh container
/// catalog. Later launches open through the stored security-scoped bookmark.
private struct StartView: View {
  @Binding var model: AppModel?
  @Binding var failure: String?
  @State private var isChoosing = false
  @State private var needsAdoption = Self.isFirstLaunch()

  var body: some View {
    Group {
      if let model {
        MainView(model: model)
      } else if failure != nil {
        failedView
      } else if needsAdoption {
        adoptView
      } else {
        ProgressView("Opening the catalog…")
      }
    }
    .frame(minWidth: 720, minHeight: 420)
    // The picker gives the grant of the picked folder for one call. The open
    // of the adopt keeps it for the session through the scope object.
    .fileImporter(isPresented: $isChoosing, allowedContentTypes: [.folder]) { result in
      guard case .success(let url) = result else { return }
      Task { await open { try await Self.makeModel(adopting: url) } }
    }
    .task {
      // The adopt choice runs first. The open waits for the choice.
      guard failure == nil, !needsAdoption else { return }
      await open { try await Self.makeModel() }
    }
  }

  private var failedView: some View {
    VStack(spacing: 16) {
      ContentUnavailableView(
        "Shelfmark Cannot Open the Catalog", systemImage: "exclamationmark.triangle",
        description: Text(failure ?? ""))
      // The grant or the folder can come back only through a new pick. The
      // retry returns to the adopt choice.
      Button("Retry") {
        failure = nil
        needsAdoption = true
      }
    }
    .background(BlueprintBackground())
  }

  private var adoptView: some View {
    ContentUnavailableView {
      Label("Where Is Your Catalog?", systemImage: "externaldrive.badge.plus")
    } description: {
      Text(
        "Shelfmark is sandboxed. Point Shelfmark at the folder that holds your existing catalog, and it keeps using that catalog in place. Or start with a catalog in its own folder.")
    } actions: {
      Button("Open an Existing Catalog…") { isChoosing = true }
      Button("Start Fresh") {
        Task { await open { try await Self.makeModel(fresh: true) } }
      }
    }
    .background(BlueprintBackground())
  }

  /// Opens the catalog with one build call and fills the model. A failure
  /// fills the failure text.
  private func open(_ build: () async throws -> AppModel) async {
    do {
      model = try await build()
    } catch {
      failure = String(describing: error)
    }
  }

  /// True when the user has not chosen a location and the container has no
  /// catalog yet. Only this first launch shows the adopt choice.
  private static func isFirstLaunch() -> Bool {
    let defaults = UserDefaults.standard
    guard defaults.string(forKey: "catalogFolder") == nil else { return false }
    let container = URL.applicationSupportDirectory.appending(
      path: "Shelfmark", directoryHint: .isDirectory)
    return !FileManager.default.fileExists(
      atPath: container.appending(path: "catalog.sqlite").path)
  }

  /// The composition root. Only this function makes the concrete types of the core.
  ///
  /// `fresh` opens the container catalog and ignores the stored location. The
  /// Start Fresh choice uses it: the user decided for a new catalog, so the
  /// resolution must not consult a stored location again. The fresh open also
  /// clears the stored location, so the decision stays for the next launch.
  private static func makeModel(adopting url: URL? = nil, fresh: Bool = false) async throws
    -> AppModel
  {
    let defaults = UserDefaults.standard
    let scope = SecurityScope()
    let dataFolder = try await Task.detached {
      try catalogFolder(scope: scope, adopted: url, fresh: fresh, defaults: defaults)
    }.value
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
      scope: scope,
      exporter: catalog,
      closer: catalog,
      // After a move the stored bookmark names the new folder. The save runs
      // while the move still holds the grant of the target, so it writes a
      // fresh security-scoped bookmark. The next launch resolves it and opens
      // the catalog at the new path without a new pick. A bookmark that the
      // save cannot make leaves no stale entry in the defaults.
      saveLocation: { url in
        let defaults = UserDefaults.standard
        defaults.set(url.path, forKey: "catalogFolder")
        if let blob = try? url.bookmarkData(
          options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil) {
          defaults.set(blob, forKey: "catalogBookmark")
        } else {
          defaults.removeObject(forKey: "catalogBookmark")
        }
      },
      dataFolder: dataFolder, previews: previews)
  }

  /// The folder of the catalog, with its access open for the session.
  ///
  /// An adopted folder keeps the grant that the picker gave, and its bookmark
  /// is durable in the defaults. An adopted folder without a catalog file is a
  /// refusal. A fresh open ignores the stored location and
  /// gives the container folder. A stored location resolves its bookmark
  /// first. A stored location without a resolving bookmark is the catalog of
  /// a build without the sandbox: the stored path opens while it exists.
  /// Anything else is a lost catalog.
  private static nonisolated func catalogFolder(
    scope: SecurityScope, adopted url: URL?, fresh: Bool, defaults: UserDefaults
  ) throws -> URL {
    if let url {
      guard scope.start(url) else { throw StartGrantError() }
      // The adopt needs a folder that holds a catalog. A folder without one is
      // a refusal: the user picked the wrong place, and Start Fresh is the
      // path for a new catalog. The refused scope ends here.
      guard FileManager.default.fileExists(
        atPath: url.appending(path: "catalog.sqlite").path)
      else {
        scope.end(url)
        throw StartNoCatalogError()
      }
      defaults.set(
        try url.bookmarkData(
          options: .withSecurityScope, includingResourceValuesForKeys: nil, relativeTo: nil),
        forKey: "catalogBookmark")
      defaults.set(url.path, forKey: "catalogFolder")
      return url
    }
    let container = URL.applicationSupportDirectory.appending(
      path: "Shelfmark", directoryHint: .isDirectory)
    if !fresh, let path = defaults.string(forKey: "catalogFolder") {
      let folder = URL(filePath: path, directoryHint: .isDirectory)
      if let blob = defaults.data(forKey: "catalogBookmark") {
        var stale = false
        let granted = try? URL(
          resolvingBookmarkData: blob, options: .withSecurityScope, relativeTo: nil,
          bookmarkDataIsStale: &stale)
        if let granted, scope.start(granted) { return granted }
      }
      if FileManager.default.fileExists(atPath: folder.path) { return folder }
      throw StartLostError()
    }
    if fresh, defaults.string(forKey: "catalogFolder") != nil {
      // The Start Fresh choice came through the Retry view: a stored location
      // exists. The decision must stick, so the stored location goes away and
      // the container path takes its place.
      defaults.set(container.path, forKey: "catalogFolder")
      defaults.removeObject(forKey: "catalogBookmark")
    }
    return container
  }
}

/// The system did not grant the access to the picked catalog folder.
private struct StartGrantError: Error, CustomStringConvertible {
  var description: String { "The system did not grant the access to the catalog folder." }
}

/// The picked folder holds no catalog of Shelfmark.
private struct StartNoCatalogError: Error, CustomStringConvertible {
  var description: String { "That folder holds no Shelfmark catalog." }
}

/// The stored catalog folder is gone, and its grant does not resolve.
private struct StartLostError: Error, CustomStringConvertible {
  var description: String {
    "The catalog folder is missing, and its access grant does not resolve. Retry, and pick the folder of the catalog."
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
