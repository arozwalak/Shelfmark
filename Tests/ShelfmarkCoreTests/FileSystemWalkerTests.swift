import Foundation
import Synchronization
import Testing

@testable import ShelfmarkCore

private func events(
  _ root: URL, excludes: [String] = [], skipHidden: Bool = false,
  walker: any FileWalker = FileSystemWalker()
) throws -> [WalkEvent] {
  var events: [WalkEvent] = []
  try walker.walk(root: root, excludes: excludes, skipHidden: skipHidden) { events.append($0) }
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

  // Plain excludes apply to folders only, so a file with that name stays.
  #expect(Set(found.map(\.relativePath)) == ["d", "d/x", "d/x/f", "d/e", "d/e/Caches"])
}

@Test func wildcardNameMatchesAtAnyDepth() throws {
  let root = try makeTree(["a/.git/config": 1, "a/.Trash/f": 1, "x.tmp/f": 1, "a/keep": 0])
  defer { try? FileManager.default.removeItem(at: root) }

  let found = entries(try events(root, excludes: [".*", "*.tmp"]))

  #expect(Set(found.map(\.relativePath)) == ["a", "a/keep"])
}

@Test func wildcardPathPatternAnchorsAtRoot() throws {
  let root = try makeTree(["Library/Caches/f/x": 1, "Users/Library/Caches/f": 1, "Library/etc": 0])
  defer { try? FileManager.default.removeItem(at: root) }

  let found = entries(try events(root, excludes: ["/Library/Caches/*"]))

  #expect(
    Set(found.map(\.relativePath))
      == ["Library", "Library/Caches", "Library/etc", "Users", "Users/Library",
          "Users/Library/Caches", "Users/Library/Caches/f"])
}

// A plain line keeps the folder-only rule. It does not exclude a FILE of the same name.
@Test func plainLinesStillExcludeFoldersOnly() throws {
  let root = try makeTree(["d/notes.bak/f": 1, "notes.bak": 1, "keep": 0])
  defer { try? FileManager.default.removeItem(at: root) }

  let found = entries(try events(root, excludes: ["notes.bak"]))

  #expect(Set(found.map(\.relativePath)) == ["d", "notes.bak", "keep"])
}

@Test func wildcardExcludesFilesByName() throws {
  let root = try makeTree(
    ["notes.tmp": 1, "x.tmp/f": 1, "keep.txt": 0, "Users/old.tmp": 1, "Users/keep.txt": 0])
  defer { try? FileManager.default.removeItem(at: root) }

  let found = entries(try events(root, excludes: ["*.tmp", "/Users/*.tmp"]))

  // A glob line excludes a file by its name, and a `/`-glob by the root path.
  // The matching folder is still pruned with its subtree.
  #expect(Set(found.map(\.relativePath)) == ["keep.txt", "Users", "Users/keep.txt"])
}

// Some file systems store names in decomposed form. A pattern in composed form must match.
@Test func globsMatchEquivalentDecomposedNames() throws {
  let root = try makeTree([:])
  defer { try? FileManager.default.removeItem(at: root) }
  // The file name is decomposed `żół`; the pattern is composed.
  let name = "z\u{307}o\u{301}\u{142}"
  try #require(mkdir(root.path + "/" + name, 0o755) == 0)
  try #require(
    FileManager.default.createFile(atPath: root.path + "/" + name + ".txt", contents: Data([0])))

  let found = entries(try events(root, excludes: ["\u{17C}*"]))

  #expect(found.isEmpty)
}

@Test func wildcardsNeverCrossSlash() {
  let pattern = ExcludePattern("/a/*b*")
  // The `*b*` part may span one path component only.
  #expect(pattern.matches(name: "xb", relativePath: "a/xb"))
  #expect(pattern.matches(name: "big", relativePath: "a/big"))
  #expect(!pattern.matches(name: "c", relativePath: "a/b/c"))
  #expect(!pattern.matches(name: "b", relativePath: "b"))
}

@Test func plainLinesKeepPreviousSemantics() throws {
  let root = try makeTree(["d/Caches/f": 1, "x/f": 1, "d/x/f": 1, "d/e/Caches": 1])
  defer { try? FileManager.default.removeItem(at: root) }

  let found = entries(try events(root, excludes: ["Caches", "/x"]))

  #expect(Set(found.map(\.relativePath)) == ["d", "d/x", "d/x/f", "d/e", "d/e/Caches"])
  let exact = entries(try events(root, excludes: ["/d/x"]))
  #expect(Set(exact.map(\.relativePath)) == ["d", "d/Caches", "d/Caches/f", "d/e", "d/e/Caches", "x", "x/f"])
}

@Test func skipHiddenDropsLeadingDotItemsOnly() throws {
  let root = try makeTree([".hidden/f": 1, ".file": 1, "plain/f": 1, "plain/.dot": 1])
  defer { try? FileManager.default.removeItem(at: root) }

  let hidden = entries(try events(root, skipHidden: true))
  #expect(Set(hidden.map(\.relativePath)) == ["plain", "plain/f"])

  let shown = entries(try events(root))
  #expect(
    Set(shown.map(\.relativePath)) == ["plain", "plain/f", "plain/.dot", ".hidden", ".hidden/f", ".file"])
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
    try FileSystemWalker().walk(root: root, excludes: [], skipHidden: false) { _ in
      visits += 1
      throw Stop()
    }
  }
  #expect(visits == 1)
}

private final class PathLog: Sendable {
  private let paths = Mutex<[String]>([])
  func add(_ path: String) { paths.withLock { $0.append(path) } }
  /// The UTF-8 bytes of each path after `root`. `String ==` ignores normalization.
  func bytes(after root: String) -> Set<[UInt8]> {
    paths.withLock { Set($0.map { Array($0.utf8.dropFirst(root.utf8.count + 1)) }) }
  }
}

// APFS ignores normalization, but some network file systems compare exact bytes.
@Test func keepsTheBytesOfPrecomposedNames() throws {
  let root = try makeTree([:])
  defer { try? FileManager.default.removeItem(at: root) }
  let folder = "caf\u{E9}"
  let subfolder = folder + "/\u{17C}\u{F3}\u{142}w"
  // Foundation URLs decompose names. Thus the test makes the items with POSIX calls.
  try #require(mkdir(root.path + "/" + folder, 0o755) == 0)
  try #require(mkdir(root.path + "/" + subfolder, 0o755) == 0)
  let listed = PathLog()
  let inspected = PathLog()
  let walker = FileSystemWalker(
    isMountPoint: { _ in false },
    listFolder: {
      listed.add($0)
      return FileSystemWalker.systemList($0)
    },
    status: {
      inspected.add($0)
      return FileSystemWalker.systemStatus($0)
    })

  let found = entries(try events(root, walker: walker))

  let expected = [Array(folder.utf8), Array(subfolder.utf8)]
  #expect(found.map { Array($0.relativePath.utf8) } == expected)
  #expect(found.last.map { Array($0.name.utf8) } == Array("\u{17C}\u{F3}\u{142}w".utf8))
  #expect(inspected.bytes(after: root.path) == Set(expected))
  #expect(listed.bytes(after: root.path) == Set(expected + [[]]))  // `[]` is the root.
}

@Test func reportsEachInspectionFailureExceptARemovedItem() throws {
  let root = try makeTree([:])
  defer { try? FileManager.default.removeItem(at: root) }
  let walker = FileSystemWalker(
    isMountPoint: { _ in false },
    listFolder: { _ in ["gone", "broken"] },
    status: { .failure(POSIXError($0.hasSuffix("gone") ? .ENOENT : .EIO)) })

  let walked = try events(root, walker: walker)

  #expect(unreadable(walked) == ["broken"])
  #expect(entries(walked).isEmpty)
}
