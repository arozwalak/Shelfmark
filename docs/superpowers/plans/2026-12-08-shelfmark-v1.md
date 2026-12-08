# Shelfmark v1 Implementation Plan

> **For agentic workers:** REQUIRED SUB-SKILL: Use superpowers:subagent-driven-development (recommended) or superpowers:executing-plans to implement this plan task-by-task. Steps use checkbox (`- [ ]`) syntax for tracking.

**Goal:** A native Mac app that catalogs disks, shares and folders, searches them offline, shows image previews and finds duplicates.

**Architecture:** `ShelfmarkCore` holds all logic behind small protocols and stores data in SQLite plus a preview folder. The `Shelfmark` SwiftUI target is the screens and the composition root. Fingerprints and previews are scan "enrichers", so later tasks add them without edits to the scanner.

**Tech Stack:** Swift 6.4 (Xcode 27.2), SwiftPM, SwiftUI, GRDB 7.12.1, SQLite FTS5 trigram, ImageIO, CryptoKit, Swift Testing.

**Spec:** `docs/superpowers/specs/2026-12-08-shelfmark-design.md`

## Global Constraints

- Platform: `.macOS(.v26)`. Local build, not sandboxed.
- `ShelfmarkCore` imports no SwiftUI and no AppKit.
- Shelfmark never writes to, renames or deletes a file on a source. No core API for that exists.
- A missing disk never removes entries.
- A new scan replaces old data only when it finishes.
- Paths in the database are relative to the source root.
- Preview box: 1024x768. Never enlarge. JPEG, quality 0.7.
- Data folder: `~/Library/Application Support/Shelfmark/`.
- Read `~/vaults/development/Guidelines/Coding Guidelines.md` before code. Dependencies are passed in; only the app builds concrete types.
- Test first (`tdd` skill). Code comments follow ASD-STE100 (`asd-ste100` skill).
- Commit locally after each task. Do not push. No remote exists.

## Review Focus

1. A disk is unplugged, or the root becomes unreadable, during a scan. Expected: the old data stays. (Task 3)
2. A folder source lies inside a disk source. Expected: one file is not reported as a duplicate of itself. (Task 10)
3. Search text holds quotes, `*`, `-` or `%`. Expected: literal match, no error. (Task 6)
4. Names with Polish or other accented letters, stored decomposed on disk. Expected: typed text finds them in any letter case. (Task 6)
5. A corrupt, empty or very large image. Expected: no preview, scan continues. (Task 9)

## Files

```
Package.swift
Scripts/build-app.sh
Sources/ShelfmarkCore/
  Model.swift                 shared value types
  FileSystemWalker.swift      FileWalker implementation
  SQLiteCatalog.swift         schema, sources, scan writing
  SQLiteCatalog+Search.swift  browse and search
  SQLiteCatalog+Duplicates.swift
  Scanner.swift               scan orchestration, EntryEnricher
  SourceIdentifier.swift      identity and connected state
  TypeClassifier.swift
  Fingerprint.swift           quick and full hash, enricher
  Preview.swift               maker, folder store, enricher
  Duplicates.swift            grouping rules, verification
  CatalogLocation.swift       location check, export
Sources/Shelfmark/
  ShelfmarkApp.swift          composition root
  SidebarView.swift  BrowserView.swift  SearchView.swift
  InspectorView.swift  DuplicatesView.swift  SettingsView.swift
  AppModel.swift
Tests/ShelfmarkCoreTests/     one file per core file, plus Fixtures.swift
```

---

### Task 1: Package and file walker

**Files:** Create `Package.swift`, `.gitignore`, `Model.swift`, `FileSystemWalker.swift`, `Fixtures.swift`, `FileSystemWalkerTests.swift`

**Interfaces — Produces:**

```swift
public struct WalkedEntry: Sendable, Equatable {
  public var relativePath: String   // "a/b.txt", no leading slash
  public var name: String
  public var isFolder, isSymlink, isPackage, isDataless: Bool
  public var size: Int64            // logical size, 0 for folders
  public var created, modified: Date?
  public var fileID: UInt64?
}
public enum WalkEvent: Sendable { case entry(WalkedEntry), unreadable(String) }
public protocol FileWalker: Sendable {
  func walk(root: URL, excludes: [String], visit: (WalkEvent) throws -> Void) throws
}
public struct FileSystemWalker: FileWalker
public enum WalkError: Error { case rootUnreadable }
```

Rules: parents are visited before children. An exclude that starts with `/` is a root-relative folder path; any other exclude is a folder name at any depth. `isDataless` comes from `lstat` flag `SF_DATALESS`. Package contents are walked.

- [ ] **Step 1:** `git init`. Create the package with targets `ShelfmarkCore`, `Shelfmark` (executable), `ShelfmarkCoreTests`, and GRDB `from: "7.12.1"`. `.gitignore`: `.build/`, `build/`.
- [ ] **Step 2:** Add `makeTree(_ paths: [String: Int]) throws -> URL` to `Fixtures.swift` (value = file size; key ending `/` = folder). Write tests:

```swift
@Test func visitsParentsBeforeChildren()      // ["a/","a/b.txt":3] -> paths ["a","a/b.txt"], size 3
@Test func skipsExcludedNamesAndRootPaths()   // excludes ["Caches","/x"]: drops "d/Caches/f", "x/f"; keeps "d/x/f"
@Test func recordsSymlinkAndDoesNotFollow()   // link to a folder: one entry, isSymlink, no children
@Test func reportsUnreadableSubfolder()       // chmod 000 -> .unreadable("locked"), walk completes
@Test func throwsForMissingOrUnreadableRoot() // WalkError.rootUnreadable
```

- [ ] **Step 3:** Run `swift test`. Expected: FAIL, types missing.
- [ ] **Step 4:** Implement `FileSystemWalker` with `FileManager` enumeration. Skip a child folder only if it is a mount point (`URLResourceKey.isVolumeKey`). Do not compare device or volume ids: on the startup disk `/Users` is a firmlink to another APFS volume and must be walked.
- [ ] **Step 5:** Run `swift test`. Expected: PASS.
- [ ] **Step 6:** Commit `feat: walk a source tree`, with the spec and this plan.

### Task 2: Catalog store

**Files:** Create `SQLiteCatalog.swift`, `SQLiteCatalogTests.swift`; modify `Model.swift`

**Interfaces — Produces:**

```swift
public enum SourceKind: String, Codable, Sendable { case disk, networkShare, folder }
public enum SourceIdentity: Codable, Equatable, Sendable {
  case volume(uuid: String, subpath: String)
  case share(address: String, subpath: String)
  case unnamedVolume(name: String, capacity: Int64, subpath: String)
}
public struct SourceDraft: Sendable { kind, name, identity, capacity: Int64?, freeSpace: Int64?, excludes: [String], previewsEnabled: Bool }
public struct Source: Sendable, Identifiable, Equatable { id: Int64, + all SourceDraft fields, lastScan: Date? }
public struct NewEntry: Sendable { walked: WalkedEntry, fingerprint: Data?, previewKey: String? }
public struct Entry: Sendable, Identifiable { id: Int64, sourceID: Int64, parentID: Int64?, name: String, isFolder: Bool, size: Int64, created, modified: Date?, ext: String, typeGroup: TypeGroup, fileID: UInt64?, fingerprint: Data?, previewKey: String? }
public enum TypeGroup: String, CaseIterable, Sendable { case image, video, audio, document, archive, other }
public struct PreviousFile: Sendable { size: Int64, modified: Date?, fingerprint: Data?, previewKey: String? }

public protocol SourceRegistry: Sendable {
  func addSource(_ draft: SourceDraft) throws -> Source
  func sources() throws -> [Source]
  func update(_ source: Source) throws
  func removeSource(_ id: Int64) throws      // catalog data only
}
public protocol ScanWriter: Sendable {
  func beginScan(sourceID: Int64) throws -> Int64
  func append(_ entries: [NewEntry], scanID: Int64) throws
  func finishScan(_ scanID: Int64) throws
  func discardScan(_ scanID: Int64) throws
  func previousChildren(sourceID: Int64, folderPath: String) throws -> [String: PreviousFile]
}
public protocol CatalogBrowser: Sendable {
  func children(sourceID: Int64, parentID: Int64?) throws -> [Entry]
}
public final class SQLiteCatalog: SourceRegistry, ScanWriter, CatalogBrowser { public init(databaseURL: URL) throws }
```

Schema (`DatabaseMigrator`, migration `v1`; `DatabasePool`): tables `source`, `scan`, `entry`. `source.currentScanID` names the live scan. `entry` has `scanID`, `parentID`, `name`, `nameKey` (NFC, lowercased) and the `Entry` fields. Index `(scanID, parentID, name)`, index `(size)`. `finishScan` sums folder sizes, flips `currentScanID` in one transaction, then deletes older rows. All reads join on `currentScanID`. `typeGroup` is `.other` until Task 6.

- [ ] **Step 1:** Write tests:

```swift
@Test func browsesTreeWithFolderSizes()          // a/(b 3, c/(d 4)) -> a.size 7, c.size 4
@Test func stagedScanIsInvisibleUntilFinished()  // children == old data before finishScan, new after
@Test func discardKeepsOldData()
@Test func openingStaleDatabaseDropsUnfinishedScans() // reopen after beginScan+append: no orphan rows
@Test func previousChildrenReturnsLiveScanFiles()
@Test func removeSourceDeletesItsEntriesOnly()
@Test func storesRelativePathsOnly()             // no stored name contains "/"
```

- [ ] **Step 2:** Run `swift test`. Expected: FAIL.
- [ ] **Step 3:** Implement `SQLiteCatalog`.
- [ ] **Step 4:** Run `swift test`. Expected: PASS.
- [ ] **Step 5:** Commit `feat: store scans atomically`.

### Task 3: Scanner

**Files:** Create `Scanner.swift`, `ScannerTests.swift`

**Interfaces — Consumes:** `FileWalker`, `ScanWriter`. **Produces:**

```swift
public protocol EntryEnricher: Sendable {
  func enrich(_ entry: inout NewEntry, at url: URL, previous: PreviousFile?, source: Source)
}
public struct ScanProgress: Sendable { files, folders: Int; bytes: Int64; currentPath: String }
public struct ScanReport: Sendable { files, folders: Int; bytes: Int64; unreadable: [String] }
public struct Scanner: Sendable {
  public init(walker: any FileWalker, writer: any ScanWriter, enrichers: [any EntryEnricher])
  public func scan(_ source: Source, root: URL, progress: @Sendable (ScanProgress) -> Void) throws -> ScanReport
}
```

Rules: write in batches of 1000. Check `Task.checkCancellation()` per entry. After the walk, check that the root is still readable and is the same volume; if not, throw `WalkError.rootUnreadable`. On any throw, call `discardScan`. Enrichers are not called for folders, symlinks or dataless files.

- [ ] **Step 1:** Write tests with a `FakeWalker` and the real catalog:

```swift
@Test func writesAllEntriesAndReportsTotals()
@Test func cancelledScanKeepsOldData()
@Test func failingWalkKeepsOldData()
@Test func rootRemovedDuringWalkKeepsOldData()   // fake deletes root, emits only .unreadable
@Test func skipsEnrichersForDatalessAndSymlinks()
@Test func passesPreviousFileToEnrichers()
```

- [ ] **Step 2:** Run `swift test`. Expected: FAIL. **Step 3:** Implement `Scanner`. **Step 4:** Run `swift test`. Expected: PASS.
- [ ] **Step 5:** Commit `feat: scan a source`.

### Task 4: Source identity

**Files:** Create `SourceIdentifier.swift`, `SourceIdentifierTests.swift`

**Interfaces — Produces:**

```swift
public struct VolumeInfo: Sendable, Equatable { root: URL, uuid: String?, name: String, capacity, freeSpace: Int64, isLocal: Bool, remountURL: URL? }
public protocol VolumeProvider: Sendable { func mountedVolumes() -> [VolumeInfo] }
public struct SystemVolumeProvider: VolumeProvider
public struct SourceIdentifier: Sendable {
  public init(volumes: any VolumeProvider)
  public func draft(for folder: URL) throws -> SourceDraft
  public func root(of source: Source) -> URL?          // nil = offline
  public func needsConfirmation(_ source: Source) -> Bool  // true for .unnamedVolume
}
```

Rules: a volume root gives `.disk` or `.networkShare`; any other folder gives `.folder`. Remove the user name and password from share addresses. The startup disk gets excludes `["/System", "/private", "/Volumes", "Caches"]`.

- [ ] **Step 1:** Write tests with a fake provider:

```swift
@Test func findsDiskByUUIDAfterMountPointChanges()
@Test func folderOnUnmountedDiskIsOffline()
@Test func shareAddressDropsCredentials()          // smb://u:p@host/s -> smb://host/s
@Test func startupDiskGetsDefaultExcludes()
@Test func volumeWithoutUUIDMatchesNameAndCapacity()  // and needsConfirmation == true
```

- [ ] **Step 2:** Run `swift test`. Expected: FAIL. **Step 3:** Implement. **Step 4:** Run `swift test`. Expected: PASS.
- [ ] **Step 5:** Commit `feat: identify sources`.

### Task 5: App shell (build step 1: scan and browse)

**Files:** Create `ShelfmarkApp.swift`, `AppModel.swift`, `SidebarView.swift`, `BrowserView.swift`, `Scripts/build-app.sh`

**Interfaces — Consumes:** Tasks 2 to 4. **Produces:** `@MainActor @Observable final class AppModel` with `sources`, `addSource(_ url:)`, `scan(_ source:)`, `cancelScan(_ id:)`, `progress: [Int64: ScanProgress]`.

- [ ] **Step 1:** Write `build-app.sh`: `swift build -c release`, assemble `build/Shelfmark.app` with bundle id `dev.shelfmark.app`, sign with the first `Apple Development` identity, else ad hoc. Print which one was used (ad hoc loses Full Disk Access on each build).
- [ ] **Step 2:** Sidebar: sources with connected/offline mark, add, scan, cancel, remove (confirm first). Middle: outline of the selected source, loaded one folder at a time. Show unreadable folders after a scan, with a button that opens the Full Disk Access settings pane. Ask for confirmation before a scan when `needsConfirmation` is true. Refresh on `NSWorkspace` mount and unmount notifications. Each scan runs in its own `Task`.
- [ ] **Step 3:** Run `Scripts/build-app.sh && open build/Shelfmark.app`. Check: add `/Volumes/M.2`, scan, browse; eject, browse again; the tree stays and shows offline.
- [ ] **Step 4:** Add the startup disk and scan. Check that `/Users` has contents. Record file count, duration and database size in the commit message.
- [ ] **Step 5:** Commit `feat: add, scan and browse sources`.

### Task 6: Search

**Files:** Create `SQLiteCatalog+Search.swift`, `TypeClassifier.swift`, `SearchTests.swift`, `SearchPerformanceTests.swift`

**Interfaces — Produces:**

```swift
public enum EntryKind: Sendable { case any, files, folders }
public enum SearchSort: Sendable { case none, name, sizeDescending }
public struct SearchQuery: Sendable { text: String = "", extensions: Set<String> = [], typeGroups: Set<TypeGroup> = [], minSize: Int64? = nil, maxSize: Int64? = nil, kind: EntryKind = .any, sourceIDs: Set<Int64> = [], sort: SearchSort = .none }
public struct SearchHit: Sendable, Identifiable { entry: Entry, sourceName: String, path: String; var id: Int64 }
public protocol CatalogSearch: Sendable { func search(_ query: SearchQuery, limit: Int, offset: Int) throws -> [SearchHit] }
public func typeGroup(forExtension ext: String) -> TypeGroup   // UTType conformance
```

Migration `v2`: FTS5 table `entry_fts` on `nameKey`, tokenizer `FTS5TokenizerDescriptor(components: ["trigram"])`, `synchronize(withTable: "entry")`. Normalize query text the same way as `nameKey`. Three or more characters: FTS, with the text quoted as one string and inner quotes doubled. Fewer: `instr(nameKey, ?)`.

- [ ] **Step 1:** Write tests:

```swift
@Test func findsSubstringInFileAndFolderNames()   // "2384" -> "IMG_2384.JPG"
@Test func filtersByExtensionTypeSizeKindSource() // one assertion per filter, and one combined
@Test func extensionFilterIgnoresCase()
@Test func treatsSpecialCharactersLiterally()     // names with " * - % ; each query returns only its file
@Test func findsDecomposedPolishNames()           // stored NFD "Żółć.txt"; "żół", "ŻÓ", "ł" all hit
@Test func hidesUnfinishedScanRows()
@Test func buildsPathFromParents()                // "a/b/c.txt"
@Test func classifiesTypes()                      // jpg,heic,nef=image; mov=video; flac=audio; pdf=document; zip=archive; xyz=other
```

- [ ] **Step 2:** Run `swift test`. Expected: FAIL. **Step 3:** Implement. **Step 4:** Run `swift test`. Expected: PASS.
- [ ] **Step 5:** Write `searchesFiveMillionEntriesUnderOneSecond`, enabled only with `SHELFMARK_PERF=1`: generate 5,000,000 entries, then assert first 100 results under 1 s for a rare substring, a common substring, a two-character text, and size filter with `.sizeDescending`.
- [ ] **Step 6:** Run `SHELFMARK_PERF=1 swift test -c release --filter FiveMillion`. If a case fails, fix the indexes or query now. If it cannot pass, stop and report the numbers to Artur.
- [ ] **Step 7:** Commit `feat: search the catalog`.

### Task 7: Search screen (build step 2)

**Files:** Create `SearchView.swift`, `InspectorView.swift`; modify `AppModel.swift`, `ShelfmarkApp.swift`

**Interfaces — Consumes:** `CatalogSearch`.

- [ ] **Step 1:** Search field and filter bar (extension, type, size range with units, files/folders, source). Results table: name, size, source, path, connected mark. Search off the main actor, cancel the previous search on each change, load pages of 200.
- [ ] **Step 2:** Inspector: details of the selection. "Reveal in Finder" is enabled only when the source is connected.
- [ ] **Step 3:** Build and open. Check: search with a disk ejected returns its files and Reveal is disabled.
- [ ] **Step 4:** Commit `feat: search screen`.

### Task 8: Fingerprints

**Files:** Create `Fingerprint.swift`, `FingerprintTests.swift`; modify `ShelfmarkApp.swift`

**Interfaces — Produces:**

```swift
public protocol Fingerprinter: Sendable { func fingerprint(of url: URL, size: Int64) throws -> Data }
public struct SampleFingerprinter: Fingerprinter
public protocol FullHasher: Sendable { func fullHash(of url: URL) throws -> Data }
public struct SHA256FullHasher: FullHasher            // reads 1 MiB chunks, checks cancellation
public struct FingerprintEnricher: EntryEnricher { public init(_ fingerprinter: any Fingerprinter) }
```

`SampleFingerprinter`: SHA-256 over size (UInt64 little-endian), then 64 KiB at the start, at `(size - 65536) / 2`, and at the end. For size up to 196,608 bytes, hash the whole file after the size.

- [ ] **Step 1:** Write tests:

```swift
@Test func equalContentGivesEqualFingerprint()
@Test func differenceInStartMiddleOrEndChangesIt()  // 1 MiB files
@Test func smallFilesHashWholeContent()
@Test func emptyAndUnreadableFilesGetNone()
@Test func reusesPreviousWhenSizeAndDateMatch()     // fake fingerprinter, call count 0
@Test func recomputesWhenSizeOrDateChanges()
```

- [ ] **Step 2:** Run `swift test`. Expected: FAIL. **Step 3:** Implement and add the enricher in the composition root. **Step 4:** Run `swift test`. Expected: PASS.
- [ ] **Step 5:** Commit `feat: fingerprint files during scan`.

### Task 9: Previews (build step 3)

**Files:** Create `Preview.swift`, `PreviewTests.swift`, `SettingsView.swift`; modify `InspectorView.swift`, `SidebarView.swift`, `ShelfmarkApp.swift`

**Interfaces — Consumes:** `FingerprintEnricher` runs first. **Produces:**

```swift
public protocol PreviewMaker: Sendable { func makePreview(of url: URL) -> Data? }
public struct ImageIOPreviewMaker: PreviewMaker
public protocol PreviewStore: Sendable {
  func contains(_ key: String) -> Bool
  func save(_ data: Data, key: String) throws
  func url(for key: String) -> URL
  func totalBytes() throws -> Int64
  func prune(keeping keys: Set<String>) throws
}
public struct FolderPreviewStore: PreviewStore { public init(folder: URL) }
public struct PreviewEnricher: EntryEnricher { public init(maker: any PreviewMaker, store: any PreviewStore) }
// added to CatalogBrowser: func previewKeys() throws -> Set<String>
```

Key = fingerprint in hex; file at `<folder>/<first 2 chars>/<key>.jpg`. Scale = `min(1, 1024/width, 768/height)` on the oriented size; pass the matching long side to `CGImageSourceCreateThumbnailAtIndex` with transform on. Only for `typeGroup == .image`, `source.previewsEnabled`, and no path component ending `.app`.

- [ ] **Step 1:** Write tests:

```swift
@Test func fitsLandscapeAndPortraitInBox()       // 4000x3000 -> 1024x768; 3000x4000 -> 576x768
@Test func neverEnlarges()                       // 200x100 stays 200x100
@Test func appliesOrientationTag()
@Test func corruptEmptyAndNonImageGiveNil()
@Test func handlesVeryLargeImage()               // 20000x20000 -> 768x768
@Test func sameFingerprintMakesOnePreview()
@Test func makesMissingPreviewForUnchangedFile() // previews turned on after first scan
@Test func skipsWhenDisabledOrInsideApp()
@Test func pruneRemovesOnlyUnusedKeys()
```

- [ ] **Step 2:** Run `swift test`. Expected: FAIL. **Step 3:** Implement. Call `prune` after a finished scan and after source removal, only when no other scan runs. **Step 4:** Run `swift test`. Expected: PASS.
- [ ] **Step 5:** Show the preview in the inspector. In settings add, per source, a preview switch and an editor for the exclude list; also show total preview size. Build; scan a photo folder; eject; previews still show.
- [ ] **Step 6:** Commit `feat: image previews`.

### Task 10: Duplicates (build step 4)

**Files:** Create `Duplicates.swift`, `SQLiteCatalog+Duplicates.swift`, `DuplicatesTests.swift`, `DuplicatesView.swift`

**Interfaces — Produces:**

```swift
public struct DuplicateGroup: Sendable, Identifiable { fingerprint: Data, size: Int64, copies: [SearchHit]; var id: Data; var wastedBytes: Int64 }  // size * (count - 1)
public protocol DuplicateReader: Sendable { func duplicateGroups(minimumSize: Int64, limit: Int, offset: Int) throws -> [DuplicateGroup] }
public enum VerificationResult: Sendable { case confirmed([[SearchHit]]), offline([SearchHit]) }
public struct DuplicateVerifier: Sendable {
  public init(hasher: any FullHasher, rootOf: @Sendable (Int64) -> URL?)
  public func verify(_ group: DuplicateGroup) throws -> VerificationResult
}
```

Group by `(size, fingerprint)`, size above 0 and at least `minimumSize`, sorted by `wastedBytes` descending. Count each physical file once: the key is (volume of the source identity, `fileID`). A `.folder` source and its disk share the volume UUID or share address. A confirmed result splits the group by full hash and drops single files.

- [ ] **Step 1:** Write tests:

```swift
@Test func groupsAcrossSources()
@Test func sameNameDifferentContentIsNotDuplicate()
@Test func ignoresEmptyAndBelowMinimum()
@Test func hardLinksCountOnce()
@Test func folderSourceInsideDiskSourceCountsFileOnce()
@Test func sortsByWastedBytes()
@Test func verifySplitsSampleCollisions()   // 1 MiB files differ at byte 100_000, outside samples
@Test func verifyReportsOfflineCopies()
@Test func verifyDoesNotConfirmChangedOrMissingFile()
```

- [ ] **Step 2:** Run `swift test`. Expected: FAIL. **Step 3:** Implement; add the index `(size, fingerprint)` in migration `v3`. **Step 4:** Run `swift test`. Expected: PASS.
- [ ] **Step 5:** Duplicates screen in the sidebar: groups marked "Likely" or "Confirmed", copies with source and path, Verify button, Reveal in Finder, minimum size field. Show: "APFS clones can appear here although they use little extra space." No delete action.
- [ ] **Step 6:** Build and check with two copies of one folder on two disks. Commit `feat: find duplicates`.

### Task 11: Catalog location and export

**Files:** Create `CatalogLocation.swift`, `CatalogLocationTests.swift`; modify `SettingsView.swift`, `ShelfmarkApp.swift`, `README.md`

**Interfaces — Produces:**

```swift
public enum LocationError: Error { case networkVolume, notEmpty }
public func validateCatalogFolder(_ url: URL, volumes: any VolumeProvider) throws
public func moveCatalog(from: URL, to: URL) throws          // copy, verify, then remove the old copy
// added to SQLiteCatalog: func export(to url: URL) throws  // GRDB backup
```

- [ ] **Step 1:** Write tests:

```swift
@Test func refusesNetworkVolume()
@Test func moveKeepsDatabaseAndPreviews()
@Test func failedMoveLeavesOriginalIntact()
@Test func exportDuringStagedScanOpensWithLiveData()
```

- [ ] **Step 2:** Run `swift test`. Expected: FAIL. **Step 3:** Implement. Disable the move while a scan runs. **Step 4:** Run `swift test`. Expected: PASS.
- [ ] **Step 5:** Settings: change location, export database. Write `README.md`: build, Full Disk Access, data location.
- [ ] **Step 6:** Run `swift test` and `Scripts/build-app.sh`. Expected: all pass, app opens. Commit `feat: move and export the catalog`.
