# Shelfmark UI Overhaul Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Restyle every Shelfmark screen as Blueprint Dark plus a light "paper blueprint" theme, with wide resizable panels and a themed scrollbar — no behavior changes.

**Architecture:** Pure token math (palettes, contrast, scroll geometry) lives in `ShelfmarkCore` and is TDD'd; SwiftUI-only styling lives in a `Theming/` folder of the app target and is launch-verified. One shared `BlueprintScrollbar` and one shared `PanelGrip`+width-persistence component are adopted screen by screen.

**Tech Stack:** Swift 6.4, SwiftUI (macOS 26), existing SwiftPM layout.

**Spec:** `docs/superpowers/specs/2026-12-11-ui-overhaul-design.md` (reads both this and the spec)

## Global Constraints

- Row bodies stay structurally one view; the flat `OutlineRows` structure stays. A regresssion to variable-view rows fails review (spec anti-goal).
- Text contrast ≥ 4.5:1 against its background in BOTH themes.
- No MacPaw 1:1 copies. Grid: 24 pt cells, only in empty space; two quiet radial corner glows.
- Panel defaults: sidebar 236 pt (range 200–360), inspector 264 pt (range 220–400); widths persist via `@AppStorage`; double-click on the grip resets to default.
- Dark theme is the default. The Settings picker switches themes live.
- Behavior unchanged: no feature churn; the SwiftUI Table column header stays stock.
- `ShelfmarkCore` imports no SwiftUI and no AppKit. New core files are plain value math.
- Read `~/vaults/development/Guidelines/Coding Guidelines.md` before code; comments ASD-STE100; TDD for core; commit per task; Co-Authored-By: Claude Code <noreply@anthropic.com>
- Agents build and launch-quit the app; they never click, never eject disks, never scan user disks. Artur does visual checks at the end (ruling R9).

## Review Focus

1. **100k-row stall regression** — theming must not add per-row conditionals to `EntryRow`/table row views. Pinned by the existing flat-list tests (`OutlineRowsTests`, 100k timings recorded in the ledger); reviewers re-verify row-body structure on every screen task.
2. **Light palette contrast failure** — pinned by Task 1's contrast tests over every required text/background pair.
3. **Scroll arithmetic degenerate cases** — viewport ≤ 0, content ≤ viewport (thumb spans fully, dragging disabled), offset drift — pinned by Task 2's tests.
4. **Stale colors after a live theme switch** — pinned by Task 3's structure rule (views read tokens via `@Environment`, never cached colors); verified in Task 10 launch steps.
5. **Panel width persistence loss** — pinned by Task 4's exact `AppStorage` keys and Task 10's relaunch verification.

---

### Task 1: Palette tokens and contrast math (core)

**Files:** Create `Sources/ShelfmarkCore/Palette.swift`, `Tests/ShelfmarkCoreTests/PaletteTests.swift`

**Interfaces — Produces:**

```swift
public struct RGB: Sendable, Equatable { public var r, g, b: Double }  // 0...1
public struct Palette: Sendable, Equatable {
  public var canvas, panel, panelBorder, grid, gridLine: RGB
  public var text, textSecondary, textOnAccent: RGB
  public var accentTop, accentBottom: RGB   // cyan→blue gradient
  public var selectionStart, selectionEnd, selectionBorder: RGB
  public var glow, thumb, thumbHover: RGB
}
public enum Palettes { public static let dark, light: Palette }
public func relativeLuminance(_ rgb: RGB) -> Double          // WCAG formula
public func contrastRatio(_ a: RGB, _ b: RGB) -> Double       // ≥ 1
```

Values are the builder's call, guided by the approved mockups (`.superpowers/brainstorm/4991-1796997414/content/`): dark canvas near `#0A1120`, cyan≈`#59D6FF`, blue≈`#3A7BFF`; light canvas near `#F2F6FB`, navy text≈`#16273D`.

- [ ] **Step 1:** Write the failing tests (RED): `bothPalettesKeepEveryTextPairAboveFourPointFive()` — assert `contrastRatio(text, canvas)`, `(text, panel)`, `(textSecondary, canvas)`, `(textSecondary, panel)`, `(textOnAccent, accentTop)`, `(textOnAccent, accentBottom)` all ≥ 4.5 for dark AND light; `lumAndRatioMath()` — white vs black = 21.0 (±0.01), `relativeLuminance(.init(r:1,g:0,b:0))` ≈ 0.2126.
- [ ] **Step 2:** Run `swift test --filter PaletteTests`. Expected: FAIL, types missing.
- [ ] **Step 3:** Implement `RGB`, `contrastRatio`, `relativeLuminance` first (tests on math turn green), then fill `Palettes` values until the pair tests pass.
- [ ] **Step 4:** Run `swift test`. Expected: PASS, all suites.
- [ ] **Step 5:** Commit `feat: palette tokens for both themes (core)`.

### Task 2: Scroll geometry math (core)

**Files:** Create `Sources/ShelfmarkCore/ScrollMath.swift`, `Tests/ShelfmarkCoreTests/ScrollMathTests.swift`

**Interfaces — Produces:**

```swift
public struct ScrollMetrics: Sendable, Equatable {
  public var viewport: Double   // visible height, >0
  public var content: Double    // total height, >0
  public var offset: Double     // scroll position, 0...(max(0, content - viewport))
  public init(viewport: Double, content: Double, offset: Double)
}
public func thumbSpan(_ m: ScrollMetrics, trackLength: Double) -> ClosedRange<Double>
// Range of thumb positions along the track in points.
// content <= viewport -> 0...trackLength (full span).
// Otherwise: start = offset / maxScroll * (trackLength - span), where
// span = max(24, trackLength * viewport / content), maxScroll = content - viewport.
public func offsetForThumb(_ fraction: Double, _ m: ScrollMetrics, trackLength: Double) -> Double
// Drag inverse. fraction = thumb start / (trackLength - span), clamped 0...1 -> offset.
```

- [ ] **Step 1:** Write failing tests (RED): `spansFullyWhenContentFits` (content 100, viewport 200, any track → `0...trackLength`, and `offsetForThumb` returns 0); `spanRatioMatchesViewportShare` (viewport 200/content 1000, track 400 → span 80, start scales with offset linearly at offset 0/400/800); `inverseRecoversTheOffset` (round-trip: `offsetForThumb(thumb-start/(track-span), m, track) == m.offset` for 3 offsets, tolerance 0.5); `clampsOutOfRangeInputs` (span 24 floor at tiny viewports; fraction < 0 → offset 0, > 1 → max).
- [ ] **Step 2:** Run `swift test --filter ScrollMathTests`. Expected: FAIL, types missing.
- [ ] **Step 3:** Implement per the formulas above.
- [ ] **Step 4:** Run `swift test`. Expected: PASS, all suites.
- [ ] **Step 5:** Commit `feat: scroll thumb math (core)`.

### Task 3: Theme environment and the Settings picker

**Files:** Create `Sources/Shelfmark/Theming/Theme.swift`; modify `Sources/Shelfmark/SettingsView.swift`, `Sources/Shelfmark/ShelfmarkApp.swift`

**Interfaces — Produces:**

```swift
enum ThemeKind: String, CaseIterable { case dark, light }        // @AppStorage("themeKind"), default "dark"
struct Theme {                        // built once per Palette + kind
  let palette: Palette
  var color(_ rgb: RGB) -> Color
  var accent: LinearGradient          // top→bottom accentTop→accentBottom
  var selection: LinearGradient
  var glow, thumb, thumbHover, panel, panelBorder, canvas, gridLine: Color   // convenience
  var gridLineOpacity: Double = 0.17; var glowOpacity: Double = 0.16
  static let radiusRow = 10.0, radiusPanel = 12.0, gridCell = 24.0
  static let spacingS = 4.0, spacingM = 8.0, spacingL = 12.0, spacingXL = 16.0, spacingXXL = 18.0
}
private struct ThemeKey: EnvironmentKey { static let defaultValue = Theme(palette: Palettes.dark) }
extension EnvironmentValues { var theme: Theme }
```

Grid + corner-glow live in one reusable `BlueprintBackground` view (grid layer 24 pt, two radial glows at 85%/-10% and -10%/110%, opacity values above) applied inside each screen. Views never construct raw `Color`s — token only (rule for Review Focus 4).

- [ ] **Step 1:** Implement `Theme`, `ThemeKey`, `BlueprintBackground`, and the `.task`-free live switch: reading `@AppStorage("themeKind")` in `MainView` and injecting `.environment(\.theme, Theme(palette: kind == .dark ? Palettes.dark : Palettes.light))`. Comments ASD-STE100.
- [ ] **Step 2:** SettingsView gains a `Picker("Theme", selection: …)` segmented Dark/Light above "Preview Files", reading/writing `themeKind`. Restyle the form rows per tokens (fields keep `.grouped` form; borders/texts from tokens).
- [ ] **Step 3:** Build and launch-quit: build succeeds; app launches and quits; **no visual assertion** (Artur verifies). Full `swift test` green.
- [ ] **Step 4:** Commit `feat: theme tokens in the app and the Settings picker`.

### Task 4: Panel grips and width persistence

**Files:** Create `Sources/Shelfmark/Theming/PanelGrip.swift`; test (if a math piece emerges) goes in an existing test file only when pure — otherwise none.

**Interfaces — Produces:**

```swift
enum PanelWidths {
  static let sidebarKey = "sidebarWidth"; static let inspectorKey = "inspectorWidth"
  static let sidebarDefault = 236.0, sidebarMin = 200.0, sidebarMax = 360.0
  static let inspectorDefault = 264.0, inspectorMin = 220.0, inspectorMax = 400.0
}
struct PanelGrip: View {
  // A 4 pt hit zone at the panel edge. Resting: nothing (or 1 pt hairline). Hover: 4x44 pt
  // cyan pill (Theme.thumb). Drag: onGeometryChange-style callback updates an AppStorage-backed
  // Binding<CGFloat>. Double-click: resets to PanelWidths.*Default. Cursor: resizeLeftRight.
  init(width: Binding<CGFloat>, min: CGFloat, max: CGFloat, default: CGFloat,
       direction: PanelGrip.Side, onPersist: () -> Void = {})
}
```

The persistence store is `@AppStorage(PanelWidths.sidebarKey)` etc. in the owning views (Task 6/7 adopt). The grip clamps to min/max on every change.

- [ ] **Step 1:** Implement `PanelWidths` + `PanelGrip` per above.
- [ ] **Step 2:** Build + full tests green. Commit `feat: resizable panel grips with persisted widths`.

### Task 5: Sidebar and toolbar restyle

**Files:** Modify `Sources/Shelfmark/SidebarView.swift`, `Sources/Shelfmark/ShelfmarkApp.swift`

**Interfaces — Consumes:** Tasks 3–4. **Produces:** sidebar footer chips with callbacks `previewsTotalDisplay: String` (from `model.totalPreviewBytes()`, cached) and `Excludes…` (opens a `.sheet` reusing the SettingsView exclude editor for `model.selectedSource`, save via `model.update`).

Spec pins: wordmark in cyan gradient text; source pills (13.5 pt rows, 11 pt padding, disk glyph, Online/Offline badge) keep the existing selection/tag/contextMenu behavior; gradient Scan Disk button (bottom) triggers `model.scan(selectedSource)` with the existing disabled/confirmation gating; **Add Source stays in the toolbar** (restyle only); Duplicates screen stays reachable (existing Section row, restyled as a pill). Grid/glow `BlueprintBackground` behind the sidebar; grid in the content column renders only via row/panel containers, not per-row.

- [ ] **Step 1:** Restyle per spec; keep every existing action and selection binding (`SidebarItem.selection` untouched).
- [ ] **Step 2:** Build, full suite green, launch-quit. Commit `feat: Blueprint sidebar and toolbar`.

### Task 6: Browse screen: permanent resizable inspector + tree restyle

**Files:** Modify `Sources/Shelfmark/BrowserView.swift`, `Sources/Shelfmark/ShelfmarkApp.swift` (MainView passes widths)

**Interfaces — Consumes:** Tasks 3–5. The browser column becomes: sources sidebar (Task 5) | tree | **permanent inspector** (no `isPresented`; always visible; "No Selection" placeholder keeps the current `ContentUnavailableView` copy). Inspector is the third column with `PanelGrip` + persisted width (Task 4 keys, clamp 220–400) and a double-click reset. Row theming: selection = `Theme.selection` gradient wash + glow (border 1 pt `selectionBorder`), radius 9 pt, hover brighten; tree scroll area hides native indicators and adopts `BlueprintScrollbar` (Task 7's component; if the component does not exist yet, adopt it in Task 7 and reference it here). Rows keep the constant-body structure (Review Focus 1); modified-date + size column values unchanged. The wordmark/screen picker move: the toolbar `Picker("Screen")` gets token restyle only.

- [ ] **Step 1:** Restructure `MainView`'s detail for `.browse` to the three-column layout; move the current `InspectorView` content into the permanent column, keeping `model.browseHit` + Reveal logic as-is.
- [ ] **Step 2:** Restyle rows/placeholder per spec; keep the flat `ForEach(tree.outline?.rows ?? [])` and `EntryRow` body a single view.
- [ ] **Step 3:** Build, full suite (including `OutlineRowsTests`) green, launch-quit. Commit `feat: Blueprint browse with permanent resizable inspector`.

### Task 7: Blueprint scrollbar component

**Files:** Create `Sources/Shelfmark/Theming/BlueprintScrollbar.swift`; adopt in `Sources/Shelfmark/BrowserView.swift` and `DuplicatesView`

**Interfaces — Consumes:** Task 2 (`ScrollMetrics`, `thumbSpan`, `offsetForThumb`). **Produces:**

```swift
struct BlueprintScrollbar: View {
  // Reads scroll geometry via .onScrollGeometry (macOS 15+). Track: 6 pt wide, rounded,
  // Theme.panelBorder tint at low opacity. Thumb: Theme.thumb, Theme.thumbHover on hover,
  // DragGesture -> offsetForThumb -> scrollTo. Draws nothing when metrics.span is full.
  // Attaches via .overlay(alignment: .trailing) inside the scrolled view's own frame.
}
```

Adoption rule: `.scrollIndicators(.hidden)` + this component on the browse tree List and the duplicates list. On the SwiftUI Table (search results), apply the same pair **if** geometry reporting works on Table in this SDK; if not, Table keeps its native indicators (accepted compromise, noted in the task report). Never draw the thumb over content: padding-right on the scroll container where it overlaps.

- [ ] **Step 1:** Implement the component per above.
- [ ] **Step 2:** Adopt on the tree and duplicates list with `.scrollIndicators(.hidden)`.
- [ ] **Step 3:** Build, full suite green, launch-quit. Commit `feat: Blueprint scrollbar on the tree and duplicates`.

### Task 8: Search screen restyle

**Files:** Modify `Sources/Shelfmark/SearchView.swift`

**Interfaces — Consumes:** Tasks 3–7. Filter bar: pickers/fields become token-styled (pill containers, 11 pt padding, tokens for borders; extension field/size fields keep behavior). Table rows themed with tokens; the stock column header stays (order/`sortOrder` bindings untouched). Inspector: same permanent resizable panel as Browse (shared `PanelWidths.inspectorWidth`), replacing the fixed `maxWidth: 320` HStack column; keeps `search.selectedHit` reading and Reveal logic. Toolbar segmented picker (Browse/Search/Duplicates) restyled.

- [ ] **Step 1:** Restyle per above; no query/sort behavior changes.
- [ ] **Step 2:** Build, full suite green, launch-quit. Commit `feat: Blueprint search screen`.

### Task 9: Duplicates, empty states, final polish

**Files:** Modify `Sources/Shelfmark/DuplicatesView.swift`, `Sources/Shelfmark/InspectorView.swift`, plus empty-state restyle on `BrowserView`/`SearchView`

- [ ] **Step 1:** Duplicates: group cards in panel language (rounded 12 pt, panel fill, 1 pt border), Likely/Confirmed badges as token pills; scrollbar already adopted (Task 7).
- [ ] **Step 2:** Inspector: big preview tile (150 pt, `Theme.panel` gradient + inset glow), label-left/value-right field rows, Reveal pinned bottom (already the layout in Browse; apply the tokens).
- [ ] **Step 3:** Empty states (`ContentUnavailableView` usages) gain `BlueprintBackground`; copy unchanged.
- [ ] **Step 4:** Build, full suite green, launch-quit. Commit `feat: Blueprint duplicates, inspector and empty states`.

### Task 10: Ship check

- [ ] **Step 1:** `swift test` — all suites green; `Scripts/build-app.sh` — success.
- [ ] **Step 2:** Launch, quit cleanly, relaunch: verify `themeKind`, `sidebarWidth`, `inspectorWidth` keys persist (defaults honored when missing).
- [ ] **Step 3:** Update the README with a "Themes" paragraph (dark default, light in Settings) and one screenshot note for later store use. Commit `docs: themes note`.
- [ ] **Step 4:** Report the visual checklist to Artur: theme switch, panel resize + double-click reset, scrollbar in tree/duplicates(+search if adopted), both themes on every screen, empty states, and a 100k-folder sanity pass.

## Left to the builder

Exact hex fills for both palettes (Task 1 direction values above), `onScrollGeometry` vs alternative API on macOS 26, grip hit-zone ergonomics, whether Table accepts the scrollbar adoption (fall back to native indicators), Settings picker placement. If the app-target code grows a pure, reusable function that a core test can reach, prefer moving it into `ShelfmarkCore` with a test.
