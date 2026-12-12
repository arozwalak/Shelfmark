# Shelfmark UI overhaul: design

Date: 2026-12-11. Status: direction approved by Artur in the visual session; this doc is the written record.

Items marked **(call)** were decided by the author, not by Artur. Correct any of them.

## Rulings from the builder check (2026-12-11)

- **Browse inspector is permanent** (Artur, 2026-12-12): the right panel is always visible; with nothing selected it shows the "No Selection" placeholder. Selection-only opening is dropped; ✕ closes no more. The resizable inspector width persists on Browse and Search.
- **(call)** The sidebar "Excludes…" chip opens the exclude editor for the selected source (sheet reuse of the current editor).
- **(call)** The gradient "Scan Disk" button is the existing per-source scan of the selected source; the weak-volume confirmation flow is untouched; Add Source stays in the toolbar.
- **(call)** Duplicates stays as it is: the screen switcher gets restyled; the sidebar holds sources only.
- **(call)** The pill detail line shows capacity when known + last-scan time; the item count appears only if a COUNT query stays cheap (builder measures at the plan stage).

## Intent

Shelfmark works but plain, and Artur wants it pleasant, with MacPaw apps (CleanMyMac et al.) as the compass — dark, rounded, friendly — **without copying their design 1:1**. The chosen direction is **Blueprint Dark**: it matches the icon and banner shelfmark-icon.jpeg/shelfmark-banner.jpeg (dark navy, blueprint grid, cyan glow), extended with light mode, roomier panels, and themed scrollbars. The polished look also feeds the App Store screenshots that publishing needs. Publishing questions (sandbox, Developer Program) stay parked until this lands.

## Goals

1. Two themes with one token set: **Blueprint Dark** (default) and light "paper blueprint". A **Theme** picker in Settings switches them live.
2. Both side panels: wider defaults, **user-resizable**, sizes **persisted** between launches, double-click on the edge resets to default.
3. A **custom themed scrollbar** on every scroll area: native scroller hidden, slim translucent track replaced by a rounded gradient thumb that brightens on hover, follows scroll, and is draggable.
4. Restyle every screen: browse, search (filter bar, table), duplicates, settings, inspector, empty states, about window.
5. Keep every behavior from the work so far: selection, arrows, spacebar Quick Look, server-side sorts, the large-folder flat-list guarantee.

## Non-goals

- No MacPaw assets, gradients 1:1, colors, or branding. The compass is an idea, not a trace.
- No animation beyond subtle (selection, hover, panel resize). No animated gradients or springy motion.
- No new features. Visual only; behavior changes are out of scope for this design.
- No SwiftUI Table header replacement: the standard column header stays (it is where sorting lives).

## Anti-goals

- The redesign must not reintroduce the 100,000-row stall: row bodies stay structurally one view; theming rides on row containers, not inside per-row conditionals. A regression here fails review.
- No contrast below 4.5:1 for text in either theme (accessibility, and it reads as "clean").

## The visual language (from the approved mockups, files in `.superpowers/brainstorm/4991-…/content/`)

- Background: deep navy with faint blueprint grid (24 pt cells), plus two quiet radial glows in the corners.
- Panels: translucent navy side panels with 1 px steel-blue borders; selection is a left-to-right cyan→blue gradient wash with an outer glow.
- Accent: cyan-to-blue gradient (scan button, links, thumbs). Text in cyan gradient for the wordmark only.
- Radii: 10–13 pt rows/pills, 12 pt panels. Spacing scale: 4/8/12/16/18 pt.
- Sidebar (default ~236 pt, range 200–360): wordmark, source pills with disk glyph, Online/Offline badge, gradient Scan Disk button, footer action chips (previews size, excludes).
- Inspector (default ~264 pt, range 220–400): large preview tile (≥150 pt), name, label/left value/right bordered fields, Reveal button pinned to bottom.
- Light theme: airy blue-white canvas, navy grid, same geometry, accent gradients deepened for contrast.
- Hover language: rows brighten slightly; grips and scrollbar thumb brighten on hover.

## Structure and the how

**(call) Approach chosen: design tokens + native SwiftUI views restyled — a hybrid.**

| Approach | Good | Bad |
|---|---|---|
| **A. Token system + native views restyled (CHOSEN)** | Keeps the existing, reviewed views and their performance fixes; accessibility and keyboard handling stay native; smallest surface. | The Table header and some scroller chrome stay stock; scrollbar needs an overlay component synced to scroll geometry. |
| B. Custom AppKit views (NSOutlineView/NSTableView) | Full chrome control, native-feel scrollbars | Rebuilds the tested browser/search UI; the large-folder perf work must be re-proven; high effort |
| C. Third-party theming library | Fast | Dependency appetite is low; license care; least idiomatic |

**Tokens:** a Swift `Theme` namespace (colors, gradients, grid, radii, spacing) injected as a `@Environment` value; a `ThemeKind` (dark/light) stored in `@AppStorage`, light live-switch. Views reference tokens only, never raw colors. Light palette lives in the second token set.

**Scrollbar:** one reusable custom component (thin track + gradient thumb) driven by scroll geometry; native indicators hidden where the API allows (`.scrollIndicators(.hidden)`); where hiding or geometry sync is not exposed (e.g. SwiftUI Table), the native scroller stays — an accepted compromise, listed per screen below. The component owns no behavior; it reads scroll-offset/height and drags via gesture.

**Resizable panels:** NavigationSplitView column width min/ideal/max; defaults doubled (sidebar ~236, inspector ~264). Persist each width in `@AppStorage` on change; double-click on the grip resets. The grip visual (short cyan pill on hover) is drawn at the column boundary.

**Grips vs scrollbar honesty:** in the mockup round these were confused; the design keeps them distinct — grips are edge-hover pills, scrollbars are edge-flush thumbs.

## Per-screen changes

- **Browse:** token theming, sidebar pills/badges/footer chips, gradient button, custom scrollbar on the tree, resize + persistence, **permanent inspector**.
- **Search:** filter bar restyle (pills for pickers, size fields), table row theming (stock header), custom scrollbar if the Table exposes it; else stock; inspector restyle.
- **Duplicates:** group cards in the panel language, status badges Likely/Confirmed restyled.
- **Settings:** Theme picker (Dark/Light), everything tokenized.
- **Empty states:** grid-backed unavailable views (unscanned, no results).
- **Inspector:** preview tile ≥150 pt, label/value rows, Reveal pinned bottom.

## Constraints

- Performance: constant row bodies; the flat visible-row structure stays; no new per-row conditionals in the List body.
- Tests: new pure logic (token contrast ratios, resize persistence values, scrollbar geometry mapping where math exists) gets tests in the existing suite; visual itself is verified by Artur.
- Platform limits: any API the SDK does not expose (Table scrollbar hiding, header tint) is accepted stock and listed in the build notes rather than fought.

## Left to the builder

- Exact color value tables for both themes (the mockups set direction, not hex codes) and the spacing/radius constants.
- The scrollbar component internals (geometry API choice on macOS 26).
- Live theme-switch timing (instant vs next-launch), and Settings layout for the picker.
- Where to store per-panel width keys, and the reset gesture target.
- The About window restyle if it exists.

## Reference

- Visual session files: `.superpowers/brainstorm/4991-1796997414/content/` (visual-style*.html, light-mode.html, layout-wide*.html).
- Style guides read as compass only: public CleanMyMac/MacPaw screenshots.
