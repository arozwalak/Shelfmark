# Wildcard excludes + hidden-file skip: design

Date: 2026-12-16. Status: approach approved by Artur (Option A). Small change; short design.

## Intent

Excludes gain glob wildcards, and each source gets a "Skip hidden items" toggle. The motivating case: `.*` to keep hidden folders out of a catalog.

## What changes

1. **Glob wildcards in the exclude list** (same one-per-line editor, same storage):
   - A line containing `*` or `?` is a wildcard pattern; plain lines keep today's exact-match behavior (every existing list keeps working).
   - `*` and `?` match within ONE path component (never cross `/`).
   - A bare wildcard pattern (e.g. `.*`, `*.tmp`) matches the folder or file NAME at any depth.
   - A `/`-prefixed wildcard (e.g. `/Library/Caches/*`) matches the root-relative PATH, pattern-anchored at the start as today's `/` rules are.
   - Patterns are compiled once per scan; the walk checks compiled patterns per item (no regex parsing on the hot path).
2. **Per-source "Skip hidden items"** toggle (macOS hidden = leading dot): `SourceDraft`/`Source` gain `skipHidden: Bool` (default false), stored via migration v6, edited in Settings and the sidebar excludes sheet, saved through the existing `SourceRegistry.update`. Hidden check is a plain leading-dot test (fast, no regex). Documented: this catches leading-dot names, not other hidden flags.
3. **No regex syntax in v1** (`re:` prefix parked by Artur's decision).

## Non-goals

- No `**` cross-component globs, no `re:` patterns, no negation rules.
- No per-file hidden-flag detection (HFS invisible bit) — leading-dot only for now.

## Left to the builder

Exact glob→matcher implementation, test list details beyond the design's cases, UI copy for the toggle's help text.
