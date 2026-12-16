import AppKit
import ShelfmarkCore
import SwiftUI

/// The duplicates screen: the minimum size, the groups, and the copies.
struct DuplicatesView: View {
  let model: AppModel
  @Bindable var duplicates: DuplicatesModel

  var body: some View {
    VStack(spacing: 0) {
      ControlBar(model: model, duplicates: duplicates)
      Divider()
      GroupsArea(model: model, duplicates: duplicates)
    }
    // One backdrop spans the whole screen. A second layer would draw the grid twice.
    .background(BlueprintBackground())
    .navigationTitle("Duplicates")
    .task { duplicates.request(through: model) }
  }
}

/// The minimum size field and the note about APFS clones.
private struct ControlBar: View {
  let model: AppModel
  @Bindable var duplicates: DuplicatesModel

  @Environment(\.theme) private var theme

  var body: some View {
    HStack(spacing: Theme.spacingM) {
      ControlPill {
        Text("Minimum size").foregroundStyle(theme.color(theme.palette.textSecondary))
        TextField(
          "Minimum size", text: $duplicates.minimumSizeText, prompt: Text("Any")
        )
        .frame(maxWidth: 64)
        Picker("Unit", selection: $duplicates.minimumUnit) {
          ForEach(SizeUnit.allCases) { unit in
            Text(unit.rawValue).tag(unit)
          }
        }
        .labelsHidden()
        .fixedSize()
      }
      Spacer()
      Text("APFS clones can appear here although they use little extra space.")
        .font(.caption)
        .foregroundStyle(theme.color(theme.palette.textSecondary))
    }
    .textFieldStyle(.plain)
    .padding(Theme.spacingM)
    .onChange(of: duplicates.filter) { duplicates.request(through: model) }
  }
}

/// One pill container of the control bar. The shape mirrors the FilterPill of the search screen.
///
/// The tint is translucent, so the blueprint grid shows through the pill.
private struct ControlPill<Content: View>: View {
  @ViewBuilder var content: Content

  @Environment(\.theme) private var theme

  var body: some View {
    HStack(spacing: Theme.spacingS) {
      content
    }
    .padding(.horizontal, 11)
    .padding(.vertical, 6)
    .background(
      RoundedRectangle(cornerRadius: Theme.radiusRow)
        .fill(theme.panel.opacity(0.35)))
    .overlay(
      RoundedRectangle(cornerRadius: Theme.radiusRow)
        .strokeBorder(theme.panelBorder.opacity(0.5)))
  }
}

/// The groups with their states, or the state of an empty screen.
private struct GroupsArea: View {
  let model: AppModel
  @Bindable var duplicates: DuplicatesModel

  var body: some View {
    if duplicates.didFail {
      ContentUnavailableView("Cannot Find Duplicates", systemImage: "exclamationmark.triangle")
    } else if duplicates.groups.isEmpty, duplicates.isRunning {
      ProgressView("Finding duplicates…")
    } else if duplicates.groups.isEmpty {
      ContentUnavailableView {
        Label("No Duplicates", systemImage: "square.on.square")
      } description: {
        Text("Every live scan has one copy of each file. Lower the minimum size or scan more.")
      }
    } else {
      List {
        ForEach(duplicates.groups) { group in
          GroupCard(model: model, duplicates: duplicates, group: group)
            .listRowInsets(EdgeInsets(top: 4, leading: 11, bottom: 4, trailing: 11))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }
        if duplicates.hasMore {
          Button("Load More") { duplicates.loadMore(through: model) }
            .listRowInsets(EdgeInsets(top: 6, leading: 11, bottom: 6, trailing: 11))
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
        }
      }
      .scrollContentBackground(.hidden)
      .scrollIndicators(.hidden)
      .blueprintScrollbar()
    }
  }
}

/// One group card: its header with the Verify action, then one row per copy.
private struct GroupCard: View {
  let model: AppModel
  @Bindable var duplicates: DuplicatesModel
  let group: DuplicateGroup

  @Environment(\.theme) private var theme

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      GroupHeader(model: model, duplicates: duplicates, group: group)
      ForEach(group.copies) { copy in
        CopyRow(model: model, copy: copy)
          .padding(.horizontal, Theme.spacingM)
          .padding(.vertical, Theme.spacingS)
      }
    }
    .background(groupCardShape)
  }

  /// The card fill and its 1 point border. The tint is translucent, so the grid shows through.
  private var groupCardShape: some View {
    RoundedRectangle(cornerRadius: Theme.radiusPanel)
      .fill(theme.panel.opacity(0.35))
      .overlay(
        RoundedRectangle(cornerRadius: Theme.radiusPanel)
          .strokeBorder(theme.panelBorder))
  }
}

/// The wasted bytes of a group, its confirmation state, and the action to verify it.
private struct GroupHeader: View {
  let model: AppModel
  @Bindable var duplicates: DuplicatesModel
  let group: DuplicateGroup

  @Environment(\.theme) private var theme

  var body: some View {
    HStack {
      VStack(alignment: .leading) {
        HStack(spacing: Theme.spacingS) {
          statusBadge
          Text("\(group.copies.count) copies")
          Text("· \(group.wastedBytes, format: .byteCount(style: .file)) wasted")
            .foregroundStyle(theme.color(theme.palette.textSecondary))
            .monospacedDigit()
        }
        Text("Each copy is \(group.size, format: .byteCount(style: .file))")
          .font(.caption)
          .foregroundStyle(theme.color(theme.palette.textSecondary))
        if let note {
          Text(note).font(.caption)
            .foregroundStyle(theme.color(theme.palette.textSecondary))
        }
      }
      Spacer()
      if duplicates.isVerifying(group) {
        Button("Cancel") { duplicates.cancelVerify(group) }
      } else {
        Button("Verify") { duplicates.verify(group, through: model) }
          .disabled(!duplicates.canVerify(group, through: model))
          .help(
            duplicates.canVerify(group, through: model)
              ? "Hashes a full read of every copy."
              : "A copy is offline or has no stored data.")
      }
    }
    .padding(.horizontal, Theme.spacingM)
    .padding(.top, Theme.spacingS)
    .padding(.bottom, Theme.spacingS)
  }

  /// The state badge of the group. A result with a set shows `Confirmed`.
  ///
  /// The capsule shape is the badge of the sidebar source pills. The Confirmed
  /// fill uses the thumb tint; the Likely fill uses the panel tint with a hairline.
  private var statusBadge: some View {
    let confirmed = duplicates.results[group.id]?.confirmed.isEmpty == false
    let shape = Capsule()
    return Text(confirmed ? "Confirmed" : "Likely")
      .font(.system(size: 9, weight: .semibold))
      .padding(.horizontal, 5)
      .padding(.vertical, 2)
      .background(
        shape.fill(confirmed ? theme.thumb.opacity(0.30) : theme.panel.opacity(0.55)))
      .overlay(
        shape.strokeBorder(theme.panelBorder.opacity(confirmed ? 0 : 0.6)))
      .foregroundStyle(
        confirmed ? theme.color(theme.palette.text) : theme.color(theme.palette.textSecondary))
      .accessibilityLabel(confirmed ? "Confirmed" : "Likely")
  }

  /// The note about the copies that stay outside the sets.
  private var note: String? {
    guard let result = duplicates.results[group.id], !result.unavailable.isEmpty else {
      return nil
    }
    let verb = result.unavailable.count == 1 ? "copy" : "copies"
    return "\(result.unavailable.count) \(verb) could not be confirmed."
  }
}

/// One copy of a group, with its source, path and the action to reveal it.
private struct CopyRow: View {
  let model: AppModel
  let copy: SearchHit

  var body: some View {
    HStack {
      Label(copy.entry.name, systemImage: "doc")
        .lineLimit(1)
        .truncationMode(.middle)
      Spacer()
      VStack(alignment: .trailing) {
        Text("\(copy.sourceName)/\(copy.path)")
          .font(.caption)
          .foregroundStyle(.secondary)
          .lineLimit(1)
          .truncationMode(.middle)
          .help("\(copy.sourceName)/\(copy.path)")
      }
      Text(copy.entry.size, format: .byteCount(style: .file))
        .foregroundStyle(.secondary)
        .monospacedDigit()
      revealButton
    }
  }

  private var revealButton: some View {
    let isConnected = model.roots[copy.entry.sourceID] != nil
    return Button {
      guard let url = model.revealURL(of: copy) else { return }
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

/// The state of the duplicates screen.
///
/// One duplicate read runs at a time. A filter change cancels the previous read.
/// The main thread starts the read. The catalog read runs on a background task.
/// One verification runs per group. The main thread cancels a running verification.
@MainActor @Observable
final class DuplicatesModel {
  /// The count of groups in one page.
  static let pageSize = 50

  /// The pause between a filter change and the read. Keystrokes arrive in one edit.
  static let pause = Duration.milliseconds(300)

  /// The text of the smallest size that a group must have.
  var minimumSizeText = ""
  var minimumUnit = SizeUnit.megabytes

  private(set) var groups: [DuplicateGroup] = []
  private(set) var isRunning = false
  private(set) var didFail = false
  /// Tells if the first read has finished at least once.
  private(set) var hasLoaded = false
  /// Tells if the query can give more groups after the last shown one.
  private(set) var hasMore = false
  /// The groups whose every copy is reachable and holds its data.
  private(set) var verifiable: Set<Data> = []
  /// The result of one verification per group.
  private(set) var results: [Data: VerificationResult] = [:]
  private(set) var verifyingIDs: Set<Data> = []

  /// All filter inputs. The view reruns the read when this value changes.
  struct Filter: Equatable {
    let sizeText: String
    let unit: SizeUnit
  }

  var filter: Filter { Filter(sizeText: minimumSizeText, unit: minimumUnit) }

  /// Builds the smallest group size from the field text. Zero finds every size.
  var minimumSize: Int64 { minimumUnit.bytes(minimumSizeText) ?? 0 }

  private var generation = 0
  private var loadTask: Task<Void, Never>?
  private var verifyTasks: [Data: Task<Void, Never>] = [:]

  /// Runs the read again after a short pause. The new request cancels the old one.
  func request(through model: AppModel) {
    generation += 1
    loadTask?.cancel()
    let token = generation
    isRunning = true
    didFail = false
    loadTask = Task {
      try? await Task.sleep(for: Self.pause)
      guard !Task.isCancelled, token == generation else { return }
      await load(.firstPage, through: model, token: token)
      if token == generation { isRunning = false }
    }
  }

  /// Loads the next page of the groups.
  func loadMore(through model: AppModel) {
    guard hasMore, !isRunning, !didFail else { return }
    generation += 1
    loadTask?.cancel()
    let token = generation
    isRunning = true
    loadTask = Task {
      await load(.nextPage, through: model, token: token)
      if token == generation { isRunning = false }
    }
  }

  private enum PageKind { case firstPage, nextPage }

  /// Reads one page of the groups from the catalog.
  private func load(_ kind: PageKind, through model: AppModel, token: Int) async {
    let minimumSize = minimumSize
    let offset = kind == .firstPage ? 0 : groups.count
    do {
      let work = model.duplicateGroupsTask(
        minimumSize: minimumSize, limit: Self.pageSize, offset: offset)
      // The cancel of this task stops the catalog read too.
      let page = try await withTaskCancellationHandler {
        try await work.value
      } onCancel: {
        work.cancel()
      }
      guard token == generation else { return }
      if kind == .firstPage {
        groups = page
        results = [:]
        verifyingIDs = []
        for task in verifyTasks.values { task.cancel() }
        verifyTasks = [:]
      } else {
        groups += page
      }
      hasLoaded = true
      hasMore = page.count == Self.pageSize
      await checkEligibility(through: model)
    } catch is CancellationError {
      // A newer request replaced this read. This is not an error.
    } catch {
      guard token == generation else { return }
      didFail = true
      hasMore = false
      model.show(error, "Shelfmark cannot find the duplicates")
    }
  }

  /// Checks which groups hold only copies that can serve a hash now.
  private func checkEligibility(through model: AppModel) async {
    guard !groups.isEmpty else {
      verifiable = []
      return
    }
    do {
      let flags = try await model.eligibilitiesTask(groups).value
      verifiable = Set(
        groups.enumerated().compactMap { index, group in
          flags[index] ? group.id : nil
        })
    } catch {
      // A failed check turns every Verify button off. A retry follows the next load.
      verifiable = []
    }
  }

  func isVerifying(_ group: DuplicateGroup) -> Bool {
    verifyingIDs.contains(group.id)
  }

  /// Tells if the user can verify the group. The state is the last page load.
  func canVerify(_ group: DuplicateGroup, through model: AppModel) -> Bool {
    verifiable.contains(group.id)
      && group.copies.allSatisfy { model.roots[$0.entry.sourceID] != nil }
  }

  /// Starts one verification. Only one runs at a time for a group.
  func verify(_ group: DuplicateGroup, through model: AppModel) {
    guard verifyTasks[group.id] == nil else { return }
    let token = generation
    results[group.id] = nil
    verifyingIDs.insert(group.id)
    let work = model.verifyTask(group)
    let task = Task {
      do {
        // The cancel of this task stops the hash reads too.
        let result = try await withTaskCancellationHandler {
          try await work.value
        } onCancel: {
          work.cancel()
        }
        guard token == generation else { return }
        results[group.id] = result
      } catch is CancellationError {
        // The user stopped the verification. This is not an error.
      } catch {
        guard token == generation else { return }
        model.show(error, "Shelfmark cannot verify the copies")
      }
      // A newer page load owns the state now. The stale task must not clear it.
      guard token == generation else { return }
      verifyingIDs.remove(group.id)
      verifyTasks[group.id] = nil
    }
    verifyTasks[group.id] = task
  }

  /// Stops the verification of one group.
  func cancelVerify(_ group: DuplicateGroup) {
    verifyTasks[group.id]?.cancel()
    verifyingIDs.remove(group.id)
  }
}
