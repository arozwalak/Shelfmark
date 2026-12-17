# Shelfmark App Store build: design

Date: 2026-12-17. Status: approach approved by Artur (Option A: sandbox always). This doc is the written record; publishing was brainstormed 2026-12-11 and resumed 2026-12-17.

Items marked **(call)** were decided by the author, not by Artur. Correct any of them.

## Intent

Ship Shelfmark on the Mac App Store as a free app: sandboxed, using Artur's icon and banner, with store metadata and screenshots. The route was decided by Artur on 2026-12-17: **App Store + sandbox** (over Developer-ID distribution) with the one-folder-pick-per-disk tradeoff accepted. **(call)** Build A, sandbox always: the repo's own builds become sandboxed too — one code path, no store/direct divergence.

## Goals

1. The app builds sandboxed and catalogs disks through security-scoped grants.
2. Adding a source: the folder picker grants access; the app stores a persistent bookmark in the catalog and re-resolves it on every launch. Rescans, previews, Quick Look, Reveal — unchanged behavior behind the grant.
3. Existing catalogs migrate: sources cataloged before the switch show a "Reconnect" state until the user re-picks their folder once. No data loss — entries and previews stay.
4. The store package: proper app icon (from `shelfmark-icon.jpeg`), screenshots, description, privacy answers, and an uploaded validated build — pending Artur's Apple Developer enrollment and App Store Connect record.

## Non-goals

- No dual entitlement builds. No `re:` patterns, no other feature work in this project.
- No App Store marketing site. The GitHub repo is the support URL.
- No in-app purchase, no licensing.

## Constraints

- App Sandbox + `com.apple.security.files.user-selected.read-only` (sources are read-only) + `files.bookmarks.app-scope` (persistent grants). Nothing else unless a named feature demands it and gets a recorded ruling.
- The app writes nowhere but its data folder and user-chosen locations (previews, move, export already do).
- The catalog stores bookmark data on the `source` row (migration v7). A stale bookmark (disk renamed on the server, permissions change) resolves to nil → the source shows offline/reconnect; a rescan never destroys entries (existing rule).
- `SourceIdentifier` keeps matching by volume UUID/share address — the bookmark only provides the grant, identity still prevents wrong-disk saves.
- Store build number convention and version bump happen at submission, not in code (left to the submission task).

## Approaches

| Approach | Good | Bad |
|---|---|---|
| **A. Sandbox always (CHOSEN by Artur)** | One code path; the app Artur runs is the app the store reviews | Daily use carries the picker UX; existing sources need one reconnect each |
| B. Dual entitlement builds | Unsandboxed daily comfort | Two paths to test forever; drift risk between them |

## The engineering (left to the plan)

- Entitlements file + build script wiring; no Full Disk Access message anymore — the connect flow becomes: picker → bookmark saved → connected.
- Core: `SQLiteCatalog` gains bookmark persistence (v7); `SourceDraft`/`Source` gain nothing visible; bookmark blob + state on the source row. `AppModel` add flow: start/stop security-scoped access around scans of a granted source; `root(of:)` resolution goes through bookmark resolution first, identifier matching second.
- The "Reconnect" state: a source with unresolvable bookmark shows a re-pick affordance in the sidebar (sheet reusing the folder picker), reusing the whole confirmation logic.
- Settings: the move/export flows gain their own grants (user-chosen locations, same pattern).
- Store packaging: icon set from the JPEG, screenshots from the polished UI, description copy, privacy declarations (no data collection), upload steps. Enrollment/record creation is Artur's manual piece.

## Verification

- Core TDD for bookmark save/resolve/stale + the scanner path through a granted scope. App behaviors are launch-verified by agents, visually by Artur (standing rule).
- Store review readiness: local validation of the archive; App Store screenshots collected by Artur.

## Reference

- Brainstorm 2026-12-11/17 (route decision), UI overhaul design (the screenshots' source), NeoFinder teardown (informing only).
