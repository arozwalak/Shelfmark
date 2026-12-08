import Foundation
import ShelfmarkCore
import Testing

private func events(
  _ root: URL, excludes: [String] = [], walker: any FileWalker = FileSystemWalker()
) throws -> [WalkEvent] {
  var events: [WalkEvent] = []
  try walker.walk(root: root, excludes: excludes) { events.append($0) }
  return events
}

private func entries(_ events: [WalkEvent]) -> [WalkedEntry] {
  events.compactMap { if case .entry(let entry) = $0 { entry } else { nil } }
}

private func unreadable(_ events: [WalkEvent]) -> [String] {
  events.compactMap { if case .unreadable(let path) = $0 { path } else { nil } }
}

private func setPermissions(_ mode: Int, _ url: URL) throws {
  try FileManager.default.setAttributes([.posixPermissions: mode], ofItemAtPath: url.path)
}

@Test func visitsParentsBeforeChildren() throws {
  let root = try makeTree(["a/": 0, "a/b.txt": 3])
  defer { try? FileManager.default.removeItem(at: root) }

  let found = entries(try events(root))

  #expect(found.map(\.relativePath) == ["a", "a/b.txt"])
  #expect(found.map(\.name) == ["a", "b.txt"])
  #expect(found.map(\.isFolder) == [true, false])
  #expect(found.map(\.size) == [0, 3])
}

@Test func recordsDatesAndFileID() throws {
  let root = try makeTree(["f": 1])
  defer { try? FileManager.default.removeItem(at: root) }
  let created = Date(timeIntervalSince1970: 1_000_000_000)
  let modified = Date(timeIntervalSince1970: 1_500_000_000.5)
  let path = root.appending(path: "f").path
  try FileManager.default.setAttributes(
    [.creationDate: created, .modificationDate: modified], ofItemAtPath: path)
  let attributes = try FileManager.default.attributesOfItem(atPath: path)

  let entry = try #require(entries(try events(root)).first)

  #expect(entry.created == created)
  #expect(entry.modified == modified)
  #expect(entry.fileID == (attributes[.systemFileNumber] as? NSNumber)?.uint64Value)
  #expect(!entry.isSymlink)
  #expect(!entry.isDataless)
}

@Test func skipsExcludedNamesAndRootPaths() throws {
  let root = try makeTree(["d/Caches/f": 1, "x/f": 1, "d/x/f": 1, "d/e/Caches": 1])
  defer { try? FileManager.default.removeItem(at: root) }

  let found = entries(try events(root, excludes: ["Caches", "/x"]))

  // A file that has an excluded name stays, because excludes apply to folders only.
  #expect(Set(found.map(\.relativePath)) == ["d", "d/x", "d/x/f", "d/e", "d/e/Caches"])
}

@Test func recordsSymlinkAndDoesNotFollow() throws {
  let root = try makeTree(["target/f": 1])
  let source = try makeTree([:])
  defer {
    try? FileManager.default.removeItem(at: root)
    try? FileManager.default.removeItem(at: source)
  }
  try FileManager.default.createSymbolicLink(
    at: source.appending(path: "link"), withDestinationURL: root.appending(path: "target"))

  let found = entries(try events(source))

  #expect(found.map(\.relativePath) == ["link"])
  #expect(found.first?.isSymlink == true)
  #expect(found.first?.isFolder == false)
}

@Test func reportsUnreadableSubfolder() throws {
  let root = try makeTree(["locked/f": 1, "open/g": 1])
  let locked = root.appending(path: "locked")
  try setPermissions(0o000, locked)
  defer {
    try? setPermissions(0o755, locked)
    try? FileManager.default.removeItem(at: root)
  }

  let walked = try events(root)

  #expect(unreadable(walked) == ["locked"])
  #expect(Set(entries(walked).map(\.relativePath)) == ["locked", "open", "open/g"])
}

@Test func marksPackagesAndWalksTheirContents() throws {
  let root = try makeTree(["Tool.app/Contents/f": 1, "plain/": 0])
  defer { try? FileManager.default.removeItem(at: root) }

  let found = entries(try events(root))

  #expect(Set(found.filter(\.isPackage).map(\.relativePath)) == ["Tool.app"])
  #expect(found.contains { $0.relativePath == "Tool.app/Contents/f" })
}

// A test cannot mount a disk. Thus the test supplies the mount point check.
@Test func skipsChildMountPoints() throws {
  let root = try makeTree(["disk/f": 1, "d/disk2/f": 1, "d/g": 1])
  defer { try? FileManager.default.removeItem(at: root) }
  let walker = FileSystemWalker { $0.lastPathComponent.hasPrefix("disk") }

  let found = entries(try events(root, walker: walker))

  #expect(Set(found.map(\.relativePath)) == ["d", "d/g"])
}

// `/dev` is a mount point on each Mac.
@Test func systemCheckFindsMountPoints() {
  #expect(FileSystemWalker.isSystemMountPoint(URL(filePath: "/dev")))
  #expect(!FileSystemWalker.isSystemMountPoint(URL(filePath: "/Users")))
}

@Test func throwsForMissingOrUnreadableRoot() throws {
  let root = try makeTree(["f": 1])
  try setPermissions(0o000, root)
  defer {
    try? setPermissions(0o755, root)
    try? FileManager.default.removeItem(at: root)
  }

  #expect(throws: WalkError.rootUnreadable) { try events(root) }
  #expect(throws: WalkError.rootUnreadable) { try events(root.appending(path: "missing")) }
}

@Test func passesVisitorErrorToCaller() throws {
  struct Stop: Error {}
  let root = try makeTree(["a/b": 1])
  defer { try? FileManager.default.removeItem(at: root) }
  var visits = 0

  #expect(throws: Stop.self) {
    try FileSystemWalker().walk(root: root, excludes: []) { _ in
      visits += 1
      throw Stop()
    }
  }
  #expect(visits == 1)
}
