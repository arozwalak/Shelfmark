# Wildcard Excludes + Hidden Skip Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** Excludes support glob wildcards (`*`, `?`, per-component), and each source can skip hidden (leading-dot) items via a persisted toggle.

**Architecture:** Core-first: a compiled glob matcher and the hidden-skip feed `FileSystemWalker` (protocol gains a parameter); the scanner passes the source's flag; the store grows `skipHidden` via migration v6; the two edit surfaces (Settings, sidebar sheet) gain the toggle. Plain-line behavior is pinned unchanged by tests.

**Tech Stack:** Swift 6.4, SwiftPM, Foundation only in core.

**Spec:** `docs/superpowers/specs/2026-12-16-wildcard-excludes-design.md`

## Global Constraints

- Core imports Foundation only (no SwiftUI/AppKit).
- Plain exclude lines keep exact semantics — name at any depth, or `/`-prefixed root-relative path. Existing lists must keep working (pinned by test).
- `*` and `?` never match `/`; wildcards are per-component. `/`-prefixed wildcard patterns anchor at the source root, matching the whole relative path case-sensitively as today.
- The walk compiles patterns once per scan (no per-item regex construction).
- `skipHidden` default false on every existing source; migration v6 adds it.
- `ShelfmarkCore` tests TDD'd (RED witnessed); app target launch-verified only (no GUI clicks; Artur does visual checks).
- Comments ASD-STE100; commits end with: Co-Authored-By: Claude Code <noreply@anthropic.com>

## Review Focus

1. An existing exclude list (plain names + `/` paths) must behave exactly as before — pinned by a "unchanged semantics" test in Task 1.
2. Wildcard must not match across `/` (`*` in `/a/*b*`-style patterns stays in its component) — pinned by test.
3. `skipHidden = true` on a source with previously-cataloged dot folders must remove them on rescan but keep non-dot data (and NOT break the unreadable-subtree carry-over) — pinned in Task 3.
4. The sidebar exclude sheet and Settings must show/save the SAME toggle without drift — verified in Task 4 by reading (both read/write the same `Source.skipHidden` through `model.update`).

---

### Task 1: Glob matcher and walker support (core)

**Files:** Modify `Sources/ShelfmarkCore/FileSystemWalker.swift` (+ new `GlobMatcher` may live there or in a new file), `Tests/ShelfmarkCoreTests/FileSystemWalkerTests.swift`

**Interfaces — Produces:**

```swift
/// One compiled exclude pattern.
public struct ExcludePattern: Sendable {
  public init(_ line: String)   // plain name, "/root/path", or glob (* ?); "/"-prefix anchors at root
  public func matches(name: String, relativePath: String) -> Bool
}
public func isGlob(_ line: String) -> Bool   // any character '*' or '?' present
// FileWalker protocol changes:
//   func walk(root: URL, excludes: [String], skipHidden: Bool, visit: (WalkEvent) throws -> Void) throws
// FileSystemWalker compiles [ExcludePattern] once in walk(); per item: skip hidden (skipHidden
// and name.hasPrefix(".")) or match(name:relativePath:). Folder pruning for name matches keeps
// working on the ancestor check the same way. Package/mount checks unchanged.
```

Semantics: glob → regex translate `*`→`[^/]*`, `?`→`[^/]`, escape the rest; bare patterns match `name`; `/`-patterns match `^` + relativePath (wildcards may appear mid-path). Existing excludes call sites pass `skipHidden: false` (scanner updates it in Task 3; test fakes just add the parameter).

- [ ] **Step 1:** Write the failing tests (RED, missing API): `wildcardNameMatchesAtAnyDepth()` (`.*` skips `.git` and `.Trash` at depth 2; `*.tmp` skips `x.tmp`); `wildcardPathPatternAnchorsAtRoot()` (`/Library/Caches/*` skips `/Library/Caches/f/x`; does NOT skip `/Users/Library/Caches/f`); `wildcardsNeverCrossSlash()` (`/a/*b*` does not match `/a/b/c`); `plainLinesKeepPreviousSemantics()` (name match at any depth + `/`-anchored exact path — copy the assertions of the existing excludes test and keep it passing); `skipHiddenDropsLeadingDotItemsOnly()` (dot folder pruned with contents; `regular` kept).
- [ ] **Step 2:** Run `swift test --filter FileSystemWalkerTests`. Expected: FAIL, API missing.
- [ ] **Step 3:** Implement per the interface (glob→`NSRegularExpression` compiled in `init`, cached; hidden check first).
- [ ] **Step 4:** Run `swift test`. Expected: PASS, all suites.
- [ ] **Step 5:** Commit `feat: glob wildcards and hidden skip in the walker (core)`.

### Task 2: Scanner passes the source flag (core)

**Files:** Modify `Sources/ShelfmarkCore/Scanner.swift`, `Tests/ShelfmarkCoreTests/ScannerTests.swift`

**Interfaces — Consumes:** Task 1's `walk(root:excludes:skipHidden:)`. **Produces:** `SourceScanner.scan` reads `source.skipHidden` (field arrives in Task 3; to compile now, read it via a defaulted extension property `public var skipHidden: Bool { false }` declared in Task 2 on `Source`, REPLACED by Task 3's stored field — no behavior, pure sequencing).

- [ ] **Step 1:** Write the failing test: `scannerPassesSkipHiddenToTheWalker()` — a `FakeWalkerWithCapture` records the flag; a fake source with `skipHidden = true` (via the extension override in the test file if the stored field does not exist yet) yields `true`.
- [ ] **Step 2:** Run `swift test --filter ScannerTests`. Expected: FAIL.
- [ ] **Step 3:** Implement the pass-through.
- [ ] **Step 4:** Run `swift test`. Expected: PASS, all suites.
- [ ] **Step 5:** Commit `feat: scanner passes skipHidden (core)`.

### Task 3: Store field and migration v6 (core)

**Files:** Modify `Sources/ShelfmarkCore/Model.swift` (SourceDraft/Source/extension removal), `Sources/ShelfmarkCore/SQLiteCatalog.swift` (v6 migration + read/write), `Tests/ShelfmarkCoreTests/SQLiteCatalogTests.swift`, `Tests/ShelfmarkCoreTests/ScannerTests.swift`

**Interfaces — Produces:** `SourceDraft.skipHidden: Bool` (init default false); `Source.skipHidden` stored field (replaces Task 2's placeholder extension); migration `v6`: `ALTER TABLE source ADD COLUMN skipHidden INTEGER NOT NULL DEFAULT 0`; `addSource`, `source(_ row:)`, `update` handle it.

- [ ] **Step 1:** Failing tests: `skipHiddenPersistsRoundTrip()` (addSource true → sources() → update false → sources()); `rescanWithSkipHiddenRemovesDotFoldersOnly()` — first scan WITH a dot folder, rescan with `skipHidden = true` and the dot folder absent only because the walker skipped it (FakeWalker emits no dot entries), and non-dot data + the unreadable-subtree carry-over still work (dot subtree was never catalogued here; assert no orphan rows).
- [ ] **Step 2:** Run `swift test --filter 'SQLiteCatalogTests|ScannerTests'`. Expected: FAIL.
- [ ] **Step 3:** Implement. Delete the Task 2 placeholder extension (compiler errors force any missed site).
- [ ] **Step 4:** Run `swift test`. Expected: PASS, all suites.
- [ ] **Step 5:** Commit `feat: skipHidden stored on sources (core)`.

### Task 4: The two toggles and copy

**Files:** Modify `Sources/Shelfmark/SettingsView.swift`, `Sources/Shelfmark/SidebarView.swift`, `README.md`

- [ ] **Step 1:** Settings: a `Toggle("Skip Hidden Items")` next to the previews toggle for the selected source, wired through the existing update pathway (copy `source`, set flag, `model.update`), disabled state follows the existing rules. The sidebar excludes sheet gains the same toggle (same source, same update path — Review Focus 4).
- [ ] **Step 2:** Help copy: the excludes editor's caption gains one sentence — "A line with `*` or `?` is a wildcard: `.*` skips hidden items, `*.tmp` skips those extensions, and a leading `/` anchors the pattern at the source root." README: one line under Rescans/Excludes about wildcards + the toggle.
- [ ] **Step 3:** Build, full core suite green, `Scripts/build-app.sh`, launch+quit (no GUI clicks; Artur verifies visually). Commit `feat: hidden-skip toggles and wildcard help copy`.
