import Foundation
import Synchronization
import Testing

@testable import ShelfmarkCore

struct ScanSupportTests {
  @Test func throttlePassesOneValuePerInterval() {
    let start = ContinuousClock.now
    let time = Mutex(start)
    let throttle = Throttle(interval: .milliseconds(250)) { time.withLock { $0 } }
    func passes(at milliseconds: Int) -> Bool {
      time.withLock { $0 = start + .milliseconds(milliseconds) }
      return throttle.passes()
    }

    #expect(passes(at: 0))
    #expect(!passes(at: 1))
    #expect(!passes(at: 249))
    #expect(passes(at: 250))
    #expect(!passes(at: 499))
    #expect(passes(at: 900))
  }

  @Test func sourceWithDeletedRootFolderIsOffline() throws {
    let folder = try makeTree(["Photos/": 0])
    defer { try? FileManager.default.removeItem(at: folder) }
    let identifier = SourceIdentifier(volumes: SystemVolumeProvider())
    let source = Source(
      id: 1, draft: try identifier.draft(for: folder.appending(path: "Photos")))

    #expect(identifier.connectedRoot(of: source)?.lastPathComponent == "Photos")
    try FileManager.default.removeItem(at: folder.appending(path: "Photos"))
    #expect(identifier.connectedRoot(of: source) == nil)
  }

  @Test func scanSkipsCatalogFolderInsideRootAndKeepsSavedExcludes() throws {
    let root = try makeTree(["data/Shelfmark/catalog.sqlite": 1, "data/other.txt": 1])
    let store = try makeTree([:])
    defer {
      try? FileManager.default.removeItem(at: root)
      try? FileManager.default.removeItem(at: store)
    }
    let catalog = try SQLiteCatalog(databaseURL: store.appending(path: "c.sqlite"))
    let identifier = SourceIdentifier(volumes: SystemVolumeProvider())
    let source = try catalog.addSource(try identifier.draft(for: root))

    let scanned = source.excluding(root.appending(path: "data/Shelfmark"), under: root)
    let report = try SourceScanner(
      walker: FileSystemWalker(), writer: catalog, enrichers: []
    ).scan(scanned, root: root) { _ in }

    #expect(scanned.excludes == ["/data/Shelfmark"])
    #expect(report.files == 1)
    #expect(try catalog.sources().first?.excludes == [])
  }

  @Test func excludesNothingForFolderThatTheRootDoesNotContain() throws {
    let tree = try makeTree(["a/": 0, "ab/": 0])
    defer { try? FileManager.default.removeItem(at: tree) }
    let source = Source(
      id: 1,
      draft: SourceDraft(
        kind: .folder, name: "a", identity: .volume(uuid: "U", subpath: "a")))

    #expect(
      source.excluding(tree.appending(path: "ab"), under: tree.appending(path: "a")).excludes == [])
    #expect(
      source.excluding(tree.appending(path: "a"), under: tree.appending(path: "a")).excludes == [])
  }
}
