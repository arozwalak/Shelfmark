import ShelfmarkCore
import SwiftUI

/// The search screen: one text field, filters, results and an inspector.
struct SearchView: View {
  let model: AppModel
  @Bindable var search: SearchModel
  let quickLook: QuickLookPanel

  /// The stored width of the inspector panel. The grip clamps the stored value.
  @AppStorage(PanelWidths.inspectorKey) private var inspectorWidth =
    Double(PanelWidths.inspectorDefault)

  @Environment(\.theme) private var theme

  var body: some View {
    VStack(spacing: 0) {
      FilterBar(model: model, search: search)
      Divider()
      HStack(spacing: 0) {
        ResultsArea(model: model, search: search, quickLook: quickLook)
        PanelGrip(
          width: inspectorWidthBinding,
          min: PanelWidths.inspectorMin,
          max: PanelWidths.inspectorMax,
          default: PanelWidths.inspectorDefault,
          direction: .trailing)
        inspectorColumn
      }
    }
    // One backdrop spans the whole screen. A second layer would draw the grid twice.
    .background(BlueprintBackground())
    .navigationTitle("Search")
  }

  /// The permanent details column. It shows "No Selection" when no result is selected.
  ///
  /// The stored width is the read source. The grip writes it, so the panel follows
  /// each drag change and the width persists live.
  private var inspectorColumn: some View {
    InspectorView(model: model, hit: search.selectedHit)
      .frame(width: CGFloat(inspectorWidth))
      .background(theme.panel.opacity(0.35))
  }

  /// Bridges the stored Double width to the CGFloat binding that the grip drives.
  private var inspectorWidthBinding: Binding<CGFloat> {
    Binding(
      get: { CGFloat(inspectorWidth) },
      set: { inspectorWidth = Double($0) })
  }
}

/// The state of the search screen.
///
/// One search runs at a time. A filter change cancels the previous search.
/// The main thread starts the search. The catalog read runs on a background task.
@MainActor @Observable
final class SearchModel {
  /// The count of results in one page.
  static let pageSize = 200

  /// The text that the names must contain.
  var text = ""
  /// The extension tokens. The user separates the tokens with spaces or commas.
  var extensionsText = ""
  var typeGroups: Set<TypeGroup> = []
  var minSizeText = ""
  var maxSizeText = ""
  var minUnit: SizeUnit = .megabytes
  var maxUnit: SizeUnit = .megabytes
  var kind: EntryKind = .any
  /// The sources to search. An empty set searches all sources.
  var sourceIDs: Set<Int64> = []
  /// A stable order. The catalog orders equal keys by entry ID, so one page never repeats.
  var sort: SearchSort = .name
  /// The sort that the table headers show and change.
  var sortOrder: [KeyPathComparator<SearchHit>] = [KeyPathComparator(\SearchHit.entry.name)]

  /// Maps the sort that the user chose with a table header, then runs the search again.
  /// The catalog sorts the whole match set: the loaded page alone would sort wrong.
  func applySortOrder(_ order: [KeyPathComparator<SearchHit>], through model: AppModel) {
    sortOrder = order
    guard let first = order.first else { return }
    switch first.keyPath {
    case \SearchHit.entry.size:
      sort = first.order == .reverse ? .sizeDescending : .sizeAscending
    case \SearchHit.entry.name:
      sort = first.order == .reverse ? .nameDescending : .name
    case \SearchHit.sourceName:
      sort = first.order == .reverse ? .sourceDescending : .sourceAscending
    default: break
    }
    request(through: model)
  }

  private(set) var hits: [SearchHit] = []
  private(set) var isSearching = false
  private(set) var didFail = false
  /// Tells if the query can give more results after the last shown one.
  private(set) var hasMore = false
  /// Tells if the first search has finished at least once.
  private(set) var hasSearched = false
  var selectedHitID: Int64?

  /// The search that runs now. A new request replaces it.
  private var currentTask: Task<Void, Never>?
  /// Counts the requests. The results of an older request are dropped.
  private var generation = 0

  var selectedHit: SearchHit? { hits.first { $0.id == selectedHitID } }

  /// The pause between a filter change and the search. Keystrokes arrive in one edit.
  static let pause = Duration.milliseconds(300)

  /// All filter inputs. The view reruns the search when this value changes.
  var filters: SearchFilters {
    SearchFilters(
      text: text, extensionsText: extensionsText, typeGroups: typeGroups,
      minSizeText: minSizeText, maxSizeText: maxSizeText, minUnit: minUnit,
      maxUnit: maxUnit, kind: kind, sourceIDs: sourceIDs, sort: sort)
  }

  /// Builds the question for the catalog from the filters.
  var currentQuery: SearchQuery {
    SearchQuery(
      text: text.trimmingCharacters(in: .whitespacesAndNewlines),
      extensions: extensions, typeGroups: typeGroups,
      minSize: minUnit.bytes(minSizeText), maxSize: maxUnit.bytes(maxSizeText),
      kind: kind, sourceIDs: sourceIDs, sort: sort)
  }

  /// The tokens of the extension field. A space or a comma separates two tokens.
  var extensions: Set<String> {
    Set(
      extensionsText.split(whereSeparator: { $0 == "," || $0.isWhitespace })
        .map(String.init)
        .filter { !$0.isEmpty })
  }

  /// Runs the search again after a short pause. The new request cancels the old one.
  func request(through model: AppModel) {
    generation += 1
    currentTask?.cancel()
    let token = generation
    isSearching = true
    didFail = false
    currentTask = Task {
      try? await Task.sleep(for: Self.pause)
      guard !Task.isCancelled, token == generation else { return }
      await load(.firstPage, through: model, token: token)
      if token == generation { isSearching = false }
    }
  }

  /// Loads the next page of the shown results.
  func loadMore(through model: AppModel) {
    guard hasMore, !isSearching, !didFail else { return }
    generation += 1
    currentTask?.cancel()
    let token = generation
    isSearching = true
    currentTask = Task {
      await load(.nextPage, through: model, token: token)
      if token == generation { isSearching = false }
    }
  }

  private enum PageKind { case firstPage, nextPage }

  /// Reads one page of the query from the model.
  private func load(_ kind: PageKind, through model: AppModel, token: Int) async {
    let query = currentQuery
    let offset = kind == .firstPage ? 0 : hits.count
    do {
      let work = model.searchTask(query, limit: Self.pageSize, offset: offset)
      // The cancel of this task stops the catalog read too.
      let page = try await withTaskCancellationHandler {
        try await work.value
      } onCancel: {
        work.cancel()
      }
      // A newer request owns the results now.
      guard token == generation else { return }
      if kind == .firstPage {
        hits = page
        selectedHitID = nil
      } else {
        hits += page
      }
      hasSearched = true
      hasMore = page.count == Self.pageSize
    } catch is CancellationError {
      // A newer request replaced this search. This is not an error.
    } catch {
      guard token == generation else { return }
      didFail = true
      hasMore = false
      model.show(error, "Shelfmark cannot run the search")
    }
  }
}

/// The units of the size bounds. The values are decimal units, as Finder shows sizes.
enum SizeUnit: String, CaseIterable, Identifiable {
  case kilobytes = "KB"
  case megabytes = "MB"
  case gigabytes = "GB"

  var id: String { rawValue }

  /// The count of bytes in one unit.
  var multiplier: Int64 {
    switch self {
    case .kilobytes: 1_000
    case .megabytes: 1_000_000
    case .gigabytes: 1_000_000_000
    }
  }

  /// Reads a size bound from the field text. It gives nil for empty or invalid text.
  func bytes(_ text: String) -> Int64? {
    let cleaned = text.replacingOccurrences(of: ",", with: ".")
    guard let value = Double(cleaned), value.isFinite, value >= 0 else { return nil }
    let bytes = value * Double(multiplier)
    // A huge bound is a bound above every size. It must not overflow.
    return Int64(min(bytes, Double(Int64.max)))
  }
}

/// All filter inputs of one search. Equal values mean one query.
struct SearchFilters: Equatable {
  var text, extensionsText: String
  var typeGroups: Set<TypeGroup>
  var minSizeText, maxSizeText: String
  var minUnit, maxUnit: SizeUnit
  var kind: EntryKind
  var sourceIDs: Set<Int64>
  var sort: SearchSort
}

/// The connected or offline mark of a source.
struct ConnectivityMark: View {
  let isConnected: Bool

  var body: some View {
    Image(systemName: isConnected ? "circle.fill" : "circle")
      .imageScale(.small)
      .foregroundStyle(isConnected ? Color.green : Color.secondary)
      .help(isConnected ? "Connected" : "Offline")
      .accessibilityLabel(isConnected ? "Connected" : "Offline")
  }
}

/// The text field and the filter controls.
private struct FilterBar: View {
  let model: AppModel
  @Bindable var search: SearchModel

  @Environment(\.theme) private var theme

  var body: some View {
    VStack(alignment: .leading, spacing: Theme.spacingM) {
      HStack(spacing: Theme.spacingM) {
        FilterPill {
          Image(systemName: "magnifyingglass").foregroundStyle(theme.textSecondary)
          TextField("Search names", text: $search.text, prompt: Text("Search names"))
        }
        Picker("Show", selection: $search.kind) {
          Text("All").tag(EntryKind.any)
          Text("Files").tag(EntryKind.files)
          Text("Folders").tag(EntryKind.folders)
        }
        .pickerStyle(.segmented)
        .filterChrome()
      }
      HStack(spacing: Theme.spacingM) {
        FilterPill {
          TextField(
            "Extensions", text: $search.extensionsText,
            prompt: Text("Extensions, for example jpg png"))
          .frame(maxWidth: 200)
        }
        SizeField(label: "Min", text: $search.minSizeText, unit: $search.minUnit)
        SizeField(label: "Max", text: $search.maxSizeText, unit: $search.maxUnit)
        TypeMenu(types: $search.typeGroups)
        SourceMenu(model: model, selection: $search.sourceIDs)
        Spacer()
      }
    }
    .textFieldStyle(.plain)
    .padding(Theme.spacingM)
    .onChange(of: search.filters) { search.request(through: model) }
  }
}

/// The chrome of one filter pill: panel tint, hairline border, and the row radius.
///
/// The tint is translucent, so the blueprint grid shows through the pill.
private struct FilterChrome: ViewModifier {
  @Environment(\.theme) private var theme

  func body(content: Content) -> some View {
    content
      .background(
        RoundedRectangle(cornerRadius: Theme.radiusRow)
          .fill(theme.panel.opacity(0.35)))
      .overlay(
        RoundedRectangle(cornerRadius: Theme.radiusRow)
          .strokeBorder(theme.panelBorder.opacity(0.5)))
  }
}

private extension View {
  func filterChrome() -> some View {
    modifier(FilterChrome())
  }
}

/// One pill container of the filter bar. The side padding is 11 pt. The top and bottom padding is 6 pt.
private struct FilterPill<Content: View>: View {
  var content: Content

  init(@ViewBuilder content: () -> Content) {
    self.content = content()
  }

  var body: some View {
    HStack(spacing: Theme.spacingS) {
      content
    }
    .padding(.horizontal, 11)
    .padding(.vertical, 6)
    .filterChrome()
  }
}

/// One bound of the size range: a number field and a unit picker.
private struct SizeField: View {
  let label: String
  @Binding var text: String
  @Binding var unit: SizeUnit

  @Environment(\.theme) private var theme

  var body: some View {
    FilterPill {
      Text(label).foregroundStyle(theme.textSecondary)
      TextField("Any", text: $text).frame(maxWidth: 64)
      Picker("Unit", selection: $unit) {
        ForEach(SizeUnit.allCases) { unit in
          Text(unit.rawValue).tag(unit)
        }
      }
      .labelsHidden()
      .fixedSize()
    }
  }
}

/// Picks the type groups that the search finds.
private struct TypeMenu: View {
  @Binding var types: Set<TypeGroup>

  var body: some View {
    Menu {
      ForEach(TypeGroup.allCases, id: \.self) { group in
        Toggle(groupName(group), isOn: binding(group))
      }
      if !types.isEmpty {
        Button("Clear") { types = [] }
      }
    } label: {
      FilterPill {
        Text(types.isEmpty ? "Type" : "Type: \(types.count)")
      }
    }
  }

  private func binding(_ group: TypeGroup) -> Binding<Bool> {
    Binding(
      get: { types.contains(group) },
      set: { if $0 { types.insert(group) } else { types.remove(group) } })
  }

  private func groupName(_ group: TypeGroup) -> String {
    group.rawValue.capitalized
  }
}

/// Picks the sources that the search covers. An empty set covers all sources.
private struct SourceMenu: View {
  let model: AppModel
  @Binding var selection: Set<Int64>

  var body: some View {
    Menu {
      Toggle(
        "All Sources",
        isOn: Binding(
          get: { selection.isEmpty },
          set: { if $0 { selection = [] } }))
      Divider()
      ForEach(model.sources) { source in
        Toggle(isOn: binding(source.id)) {
          HStack {
            ConnectivityMark(isConnected: model.roots[source.id] != nil)
            Text(source.name)
          }
        }
      }
    } label: {
      FilterPill {
        Text(selection.isEmpty ? "Sources" : "Sources: \(selection.count)")
      }
    }
  }

  private func binding(_ id: Int64) -> Binding<Bool> {
    Binding(
      get: { selection.contains(id) },
      set: { if $0 { selection.insert(id) } else { selection.remove(id) } })
  }
}

/// The results table with the states of an empty screen.
private struct ResultsArea: View {
  let model: AppModel
  @Bindable var search: SearchModel
  let quickLook: QuickLookPanel

  @Environment(\.theme) private var theme

  var body: some View {
    if search.didFail {
      ContentUnavailableView("Cannot Run the Search", systemImage: "exclamationmark.triangle")
    } else if search.hits.isEmpty, search.isSearching {
      ProgressView("Searching…")
    } else if search.hits.isEmpty {
      ContentUnavailableView {
        Label(
          search.hasSearched ? "No Results" : "Search",
          systemImage: "magnifyingglass")
      } description: {
        Text(
          search.hasSearched
            ? "The text and the filters find nothing. Change one and search again."
            : "Shelfmark searches the names of every source. Change the text or a filter.")
      }
    } else {
      VStack(spacing: 0) {
        table
        Divider()
        footer
      }
    }
  }

  private var table: some View {
    Table(
      search.hits, selection: $search.selectedHitID,
      sortOrder: Binding(
        get: { search.sortOrder },
        set: { search.applySortOrder($0, through: model) })
    ) {
      TableColumn("Name", value: \.entry.name) { hit in
        Label(hit.entry.name, systemImage: hit.entry.isFolder ? "folder" : "doc")
          .lineLimit(1).truncationMode(.middle)
      }
      .width(min: 150, ideal: 240)
      TableColumn("Size", value: \.entry.size) { hit in
        Text(hit.entry.size, format: .byteCount(style: .file))
          .foregroundStyle(theme.textSecondary)
          .monospacedDigit()
      }
      TableColumn("Source", value: \.sourceName) { hit in
        Text(hit.sourceName).foregroundStyle(theme.textSecondary).lineLimit(1)
      }
      TableColumn("Path") { hit in
        Text(hit.path)
          .foregroundStyle(theme.textSecondary)
          .lineLimit(1).truncationMode(.middle)
          .help(hit.path)
      }
      TableColumn("") { hit in
        ConnectivityMark(isConnected: model.roots[hit.entry.sourceID] != nil)
      }
      .width(24)
    }
    // The spacebar opens Quick Look, like in Finder. The list of items is the whole
    // result page, so the arrow keys page through the results.
    .onKeyPress(.space) {
      guard let hit = search.selectedHit,
        let found = model.quickLookItems(of: search.hits, startID: hit.id)
      else { return .ignored }
      quickLook.open(found.items, start: found.start)
      return .handled
    }
    // The tint keys the native selection highlight to the theme thumb color.
    .tint(theme.thumb)
    // The hidden backdrop lets the blueprint grid show through the table rows.
    .scrollContentBackground(.hidden)
  }

  private var footer: some View {
    HStack {
      Text("\(search.hits.count.formatted()) shown").foregroundStyle(theme.textSecondary)
      Spacer()
      if search.isSearching {
        ProgressView().controlSize(.small)
      } else if search.hasMore {
        Button("Load More") { search.loadMore(through: model) }
      }
    }
    .padding(.horizontal, 8)
    .padding(.vertical, 6)
  }
}
