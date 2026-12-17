# App Store Sandbox Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Shelfmark builds fully sandboxed for the Mac App Store: security-scoped bookmarks for every source (and the catalog folder), an adopt-existing-catalog first launch, a Reconnect affordance, and store packaging short of Artur's manual submission steps.

**Architecture:** Core-first: the `source` table gains a bookmark blob (migration v7) round-tripped through `SourceRegistry`. App-side, one `SecurityScope` helper opens/stops access; sources resolve `root` through bookmark first, identifier second; the first launch adopts the old catalog by grant, not copy. Packaging (icon, entitlements) lands in the build script.

**Tech Stack:** Swift 6.4, SwiftUI (macOS 26), GRDB, AppKit (NSPersistedDomain? no — plain security-scoped bookmark APIs).

**Spec:** `docs/superpowers/specs/2026-12-17-appstore-sandbox-design.md`

## Global Constraints

- Entitlements exactly: `com.apple.security.app-sandbox`, `files.user-selected.read-write` (recorded ruling: move/export write), `files.bookmarks.app-scope`. No other entitlement without a recorded ruling.
- The hidden gate/exclude behavior and every existing scan rule are untouched. The sandbox work adds grants, never changes identity matching (volume UUID/share address still guards wrong-disk saves).
- A resolved source keeps scope active for the app session (start access once per source when its bookmark resolves; end access on app termination). Documented at the helper.
- Rescan never destroys entries; a stale bookmark never removes data (existing rule), it demotes the source to Reconnect.
- Core (ShelfmarkCore) imports Foundation only; bookmarks are opaque blobs (no parsing in core).
- TDD for core (RED witnessed, Swift Testing); app target launch-verified only; agents never click the GUI and never pick folders in real dialogs (fakes/stubs only); Artur verifies visuals and drives the store steps.
- Comments ASD-STE100; commit per task; trailer: Co-Authored-By: Claude Code <noreply@anthropic.com>
- The repo is PUBLIC: nothing private in code, commits, or README.

## Review Focus

1. **Scope leaks:** every file read that comes from a granted source (scanner walk, preview maker, Quick Look real-file, Reveal) must sit inside resolved scope — a reader outside scope is silent ENOENT. Tests pin the helper; the wiring is review-checked per task.
2. **Stale bookmark never deletes:** resolution failure demotes to Reconnect; no code path may call `removeSource` from a resolution failure — pinned in Task 3.
3. **Adoption is idempotent:** first-launch adoption must not re-prompt after a successful grant, and "Start Fresh" must not strand an existing catalog silently — pinned in Task 4's structure + Artur's drive.
4. **Double-grant hazards:** `startAccessing` twice on one URL is a no-op on macOS, but the helper must be idempotent with balanced end-access — pinned by the helper design in Task 2 and review.

---

### Task 1: Core bookmark persistence (v7)

**Files:** Modify `Sources/ShelfmarkCore/SQLiteCatalog.swift` (v7 migration, addSource/update/mapper), `Sources/ShelfmarkCore/Model.swift`; Test: `Tests/ShelfmarkCoreTests/SQLiteCatalogTests.swift`

**Interfaces — Produces:**

```swift
public struct SourceDraft: Sendable { /* existing fields + */ public var bookmark: Data? }   // default nil, placed last
public struct Source: Sendable { /* existing fields + */ public var bookmark: Data? }        // copied from draft
// SourceRegistry additions:
func setBookmark(_ data: Data?, sourceID: Int64) throws
func bookmark(ofSource sourceID: Int64) throws -> Data?      // nil when none/stale row
```

- Migration `v7`: `ALTER TABLE source ADD COLUMN bookmark BLOB` (nullable).
- `addSource` inserts it; the row mapper reads it; `update` carries it (full-row write, unchanged pattern); `setBookmark` is a targeted single-column write (not the full row) and `bookmark(ofSource:)` reads one row.
- [ ] **Step 1:** RED tests in `SQLiteCatalogTests`: `bookmarkRoundTripsThroughAddSourceAndRead()`; `setBookmarkUpdatesOnlyTheBookmarkColumn()` (write `lastScan` first, assert it survives `setBookmark`); `updateCarriesTheBookmark()` (existing update path must not wipe an existing blob).
- [ ] **Step 2:** Run `swift test --filter SQLiteCatalogTests`. Expected: FAIL (missing API).
- [ ] **Step 3:** Implement per the interface.
- [ ] **Step 4:** Run `swift test`. Expected: PASS, all suites.
- [ ] **Step 5:** Commit `feat: source bookmarks in the catalog (core)`.

### Task 2: SecurityScope helper and AddSource grant (app)

**Files:** Create `Sources/Shelfmark/Theming/../Accessibility/`-no — create `Sources/Shelfmark/Sandbox/SecurityScope.swift`; modify `Sources/Shelfmark/AppModel.swift`, `Sources/Shelfmark/SidebarView.swift` (add-flow), `Sources/Shelfmark/ShelfmarkApp.swift` (composition root wires it)

**Interfaces — Consumes:** Task 1. **Produces:**

```swift
/// Opens and ends security-scoped access. Idempotent per URL: a second start is a no-op,
/// end balances the started count. `start(_ url: URL) -> Bool` (false when access failed),
/// `end(_ url: URL)`. The resolved scope stays open for the app session (documented).
final class SecurityScope: Sendable   // Mutex-backed counts; no Theme dependency
// AppModel additions:
func addSource(fromImported url: URL)   // picker-granted URL: start scope, create bookmark,
                                        // beginScan-compatible draft via existing SourceIdentifier, store blob, stop scope
func sourceRoot(_ source: Source) -> URL?   // resolution: bookmark first (start scope on success),
                                            // then existing identifier matching; nil => Reconnect state
```

- `addSource(fromImported:)` replaces the direct `model.addSource(url)` call in the fileImporter callback: start scope on the granted URL, build the draft exactly as today (`SourceIdentifier.draft`), create the bookmark data, keep scope open, insert with the blob.
- The scan path (`SourceScanner.scan`) is untouched: sources carry scope from resolution.
- [ ] **Step 1:** Implement `SecurityScope` + the two AppModel functions; the fileImporter callback switches to `addSource(fromImported:)`.
- [ ] **Step 2:** Build, full core suite green, build-app, launch+quit. Commit `feat: security-scoped source grants`.

### Task 3: Reconnect state and re-pick (app)

**Files:** Modify `Sources/Shelfmark/SidebarView.swift` (source row + sheet), `Sources/Shelfmark/AppModel.swift`, `Sources/Shelfmark/ShelfmarkApp.swift`

**Interfaces — Consumes:** Tasks 1–2. **Produces:** `func reconnect(_ source: Source, fromImported url: URL)` — verifies the picked folder is still the same identity (reuse the existing `confirmsShownRoot`-style check when applicable; a renamed server path keeps the identity via `SourceIdentifier` matching), replaces the bookmark via `setBookmark`, starts scope, refreshes.

- Behavior: a source whose bookmark fails to resolve shows the same row visuals with a "Reconnect" affordance (badge, `theme.thumb`-tinted, help text); clicking opens the folder picker; a mismatched pick shows the existing error path. NO data removal ever (Review Focus 2).
- [ ] **Step 1:** Implement the affordance + `reconnect`.
- [ ] **Step 2:** Build, full suite green, launch+quit. Commit `feat: reconnect grant for stale sources`.

### Task 4: Adopt-existing-catalog first launch (app)

**Files:** Modify `Sources/Shelfmark/ShelfmarkApp.swift` (StartView states), `Sources/Shelfmark/Sandbox/SecurityScope.swift` users, `README.md`

**Interfaces — Consumes:** Tasks 1–3. **Produces:** StartView gains a third state before "Opening the catalog…": when no `catalogFolder` default exists AND the container-catalog file does not exist, show **Adopt or Fresh**:

```swift
// "Open an existing catalog…"  -> folder picker (read-write grant) -> SecurityScope.start (kept for session)
//                                -> persist the catalog-folder bookmark in UserDefaults.standard
//                                -> saveLocation(url), relaunch flow skipped (in-place open)
// "Start fresh"               -> current default container path, existing flow
```

The adoption grant persists via UserDefaults-stored bookmark data (`catalogBookmark` key) so later launches re-resolve without prompting; resolution failure falls back to the picker state. README gains a "First launch / sandbox" section (adopt vs fresh, one paragraph).

- [ ] **Step 1:** Implement the state machine + persistence + README section.
- [ ] **Step 2:** Build, full suite green, launch+quit (the container test folder is fresh — the Adopt state is expected on agent launches; do NOT click: quit after observing the state renders, then note it). Commit `feat: adopt or fresh first launch`.

### Task 5: Store packaging (icon, entitlements, copy)

**Files:** Modify `Scripts/build-app.sh` (entitlements + icon), Create `Scripts/make-icon.sh`, `Resources/` (icon set + entitlements file), Create `docs/store/` (description.md, keywords.txt, privacy-answers.md, submit-steps.md)

**Interfaces — Consumes:** Tasks 1–4. **Produces:** `build/Shelfmark.app` with sandbox entitlements + app icon; a submission runbook for Artur.

- Icon: `Scripts/make-icon.sh` composes `shelfmark-icon.jpeg` into an `.icns` (1024 canvas, macOS rounded-square inset per HIG, `sips`/`iconutil`, no external deps) into `Resources/`; build-app embeds `CFBundleIconFile` + `LSApplicationCategoryType`.
- Entitlements file in `Resources/appstore.entitlements` with exactly the Global Constraints set; build-app signs with `--entitlements` when a `--appstore` flag is passed, and ALSO by default for the local build (Route A: sandbox always).
- Copy: store description (concise, no em-dashes, matches the banner tone), keywords, privacy answers (no data collection — no Third-Party SDKs; catalog is local), and a step-by-step submit-steps doc for Artur: App Store Connect record (bundle id `dev.shelfmark.app`), archive+upload via `xcrun altool` with his credentials (his keychain), review notes pointing at GitHub.
- [ ] **Step 1:** Icon script + entitlements + build script wiring; verify `codesign -d --entitlements -` shows the three keys and the app shows its icon (read the built bundle).
- [ ] **Step 2:** Store copy files. Commit `feat: app store packaging`.

### Task 6: Ship check

- [ ] **Step 1:** Full suite (all green), build-app, launch+quit; `codesign --display --entitlements` verified; README complete.
- [ ] **Step 2:** Verify (read-only) the built app: entitlements present, icon file present, version string set.
- [ ] **Step 3:** Commit any residual docs; report to Artur the HANDOVER list: enroll + create ASC record + drive the first-launch Adopt picker + take 3 screenshots + upload.

## Left to the builder

The exact bookmark-blob storage column choice if v7's ALTER needs adjusting for size, SecurityScope's count keying (by absolute path string), re-pick identity verification depth (reuse `confirmScan` flow vs a lighter check — prefer the lightest correct one), copy tone in docs/store/, screenshot staging approach.
