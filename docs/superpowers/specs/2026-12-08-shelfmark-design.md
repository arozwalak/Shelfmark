# Shelfmark: design

Date: 2026-12-08. Status: approved by Artur 2026-12-08. "Shelfmark" is a working name.

Items marked **(call)** were decided by the author, not by Artur. Correct any of them.

## Intent

Artur wants one catalog of all his disks: internal, external and network. The catalog holds every file and the folder structure. He searches it by name, type and size, looks at small previews of images, and finds duplicates.

**(call)** The catalog answers searches while a disk is not connected.

## Goals

1. Add a disk, network share or folder as a source, and scan it.
2. Browse the folder tree of any source, connected or not.
3. Search file and folder names. Filter by extension, type, size and source.
4. Show a preview of each image, within 1024x768.
5. Find duplicate files in one source and across sources.
6. Keep the catalog readable by a web view that comes later.

## Non-goals (version 1)

- Web view. It gets its own design. Version 1 only keeps the data ready for it.
- Metadata editing, tags, ratings, albums.
- Video or document previews. Similar-photo search. Content (full text) search.
- Importing other catalog formats.
- Cloud API sources. A cloud folder that macOS shows as a normal folder can be added as a folder source.
- Mac App Store, other users, licensing.

## Anti-goals

- Shelfmark never writes to, renames or deletes a file on a source. **(call)** The duplicate screen offers "Reveal in Finder" only.
- A missing disk never removes entries from the catalog.
- Previews do not fill the system disk without the user seeing it.

## Constraints

- Native Swift. SwiftUI app. SQLite storage.
- **(call)** macOS 26 or newer. Local build, not sandboxed. The app asks for Full Disk Access and shows which folders it could not read.
- **(call)** Search returns first results in under 1 second with 5 million entries. Artur's internal disk alone holds about 6 million files, so test this with generated data early.

## Approaches

| Approach | Good | Bad |
|---|---|---|
| **A. Native Swift core and SwiftUI app** | macOS gives volume events and image decoding (HEIC, RAW) | Web screens are written from scratch later. Linux boxes are scanned over mounted shares |
| B. Tauri with a Rust core | Screens mostly reused on the web. Core runs on Linux | Less native. HEIC and RAW previews become our work |
| C. Background service first, app as client | Web view is cheap later | Server work before the first search |

Artur picked A on 2026-12-08. He also picked "Mac app first, web view later" over "Mac only" and "server first".

## Structure

Two Swift package targets:

- `ShelfmarkCore`: all logic. No UI imports.
- `ShelfmarkApp`: SwiftUI screens and the composition root, which builds the concrete parts and passes them in.

The core depends on these seams. Each has one job and a fake for tests.

| Seam | Job |
|---|---|
| `SourceIdentifier` | Tell which source a mounted volume or folder is |
| `FileWalker` | Return the entries under a root |
| `Fingerprinter` | Return a content fingerprint of a file |
| `PreviewMaker` | Return a preview image of a file, or none |
| `CatalogStore` | Save a scan |
| `CatalogSearch` | Read, browse and search |

## Data

One SQLite database and one preview folder, in `~/Library/Application Support/Shelfmark/`. **(call)** The user can move both to another local disk. A network location is refused, because SQLite is not safe there.

- **Source:** id, kind (disk, network share, folder), display name, volume UUID or share address, capacity, free space, last scan time.
- **Entry:** source, parent entry, name, is folder, size, created, modified, extension, type group, file identifier, fingerprint, preview key.
- Folder size is the sum of its contents.
- Paths in the database are relative to the source root.
- The database stores its schema version.
- Name search uses a SQLite FTS5 trigram index. Queries of one or two characters use a plain scan of names.

## Scanning

- The user starts a scan. **(call)** No automatic scans in version 1.
- A scan runs in the background, shows progress, and can be cancelled. Several sources can scan at once.
- A new scan replaces the old data of that source only when it finishes. A cancelled, failed or disconnected scan keeps the old data.
- A file with the same path, size and modified time keeps its fingerprint and preview. Rescans are then much faster.
- Symbolic links are recorded and not followed. Other volumes mounted inside a source are skipped.
- Cloud files that are not downloaded are recorded by name and size. Shelfmark does not read their content, because that downloads them.
- **(call)** The contents of packages (apps, photo libraries) are indexed. Previews are not made for images inside apps.
- **(call)** Each source has an exclude list. The internal disk starts with system folders and caches excluded.
- A volume without a UUID is matched by name and capacity, and the user confirms the match.

## Previews

- Images only, including HEIC and the RAW formats that macOS reads.
- Longest fit inside 1024x768. Never enlarge a small image.
- **(call)** JPEG at medium quality, so that a browser can show it later. Estimate: 80 to 150 KB each, so 100,000 images take 8 to 15 GB.
- Previews are made during the scan, because the disk can be absent later. **(call)** Previews can be turned off per source, and the app shows the space they use.
- Files with the same fingerprint share one preview.

## Search

One search field for names, with filters: extension, type group (image, video, audio, document, archive, other), size range, files or folders, source. Each result shows name, size, source, path and a connected or offline mark. "Reveal in Finder" works when the source is connected.

## Duplicates

A duplicate is a file with identical content. Same name alone does not count.

Two levels:

1. **Likely.** The scan stores a quick fingerprint: file size plus a hash of samples from the start, middle and end. This works across offline disks.
2. **Confirmed.** The user selects a group and asks to verify. The app reads the full files and compares full hashes. The disks must be connected.

**(call)** Full hashes of every file during the scan were rejected, because they make large and network scans very slow.

- Empty files are ignored. The user can set a minimum size.
- Hard links to one file are not duplicates.
- The list is sorted by space that the extra copies use. APFS clones can appear as duplicates although they use little extra space; the screen says so.

## Screen layout

**(call)** A standard Mac window: sources in the left sidebar, folder tree or results table in the middle, preview and details on the right. Duplicates is a separate sidebar item. Visual details are left to the build.

## Web view readiness

A later reader needs only a copy of the database and the preview folder. The app can export a consistent copy of the database while it runs. Where the reader runs and how it gets updates is decided in its own design.

## Build order

Each step ends in a usable app.

1. Add a source, scan, browse the tree offline.
2. Search and filters.
3. Previews.
4. Duplicates.

## Testing

Test-first for `ShelfmarkCore`. Scanner tests use temporary folders. Preview and fingerprint tests use small sample files. A generated catalog of 5 million entries checks search speed.

## Left to the builder

The SQLite library (GRDB is the expected choice), the hash function, schema details, concurrency design, preview folder layout, and icon.

## Reference

NeoFinder teardown: `~/workspace/jarvis/reports/2026-12-08-neofinder-re.md`. It informs the problem only. Shelfmark takes no code, format, art or text from it.
