import Foundation
import Testing

@testable import ShelfmarkCore

struct SourceIdentifierTests {
  @Test func findsDiskByUUIDAfterMountPointChanges() throws {
    let disk = try makeVolumeRoot(["Photos/2020/": 0])
    defer { remove(disk) }
    let draft = try identifier(volume(disk, uuid: "U1")).draft(
      for: disk.appending(path: "Photos/2020"))

    let later = identifier(
      volume("/Volumes/Other", uuid: "U2"), volume("/Volumes/Disk 1", uuid: "U1"))

    #expect(draft.identity == .volume(uuid: "U1", subpath: "Photos/2020"))
    #expect(later.root(of: Source(id: 1, draft: draft))?.path == "/Volumes/Disk 1/Photos/2020")
  }

  @Test func folderOnUnmountedDiskIsOffline() throws {
    let disk = try makeVolumeRoot(["Photos/": 0])
    defer { remove(disk) }
    let draft = try identifier(volume(disk, uuid: "U1")).draft(for: disk.appending(path: "Photos"))

    let later = identifier(volume("/", uuid: "SYSTEM"))

    #expect(draft.kind == .folder)
    #expect(draft.name == "Photos")
    #expect(draft.capacity == 1000)
    #expect(draft.freeSpace == 500)
    #expect(draft.excludes == [])
    #expect(draft.previewsEnabled)
    #expect(later.root(of: Source(id: 1, draft: draft)) == nil)
  }
  @Test func shareAddressDropsCredentials() throws {
    let share = try makeVolumeRoot([:])
    defer { remove(share) }
    let draft = try identifier(
      volume(
        share, name: "s", isLocal: false, remountURL: URL(string: "smb://u:p@host/s"))
    ).draft(for: share)

    let later = identifier(
      volume(
        "/Volumes/s-1", isLocal: false, remountURL: URL(string: "smb://other:secret@HOST/s/")))

    #expect(draft.kind == .networkShare)
    #expect(draft.name == "s")
    #expect(draft.identity == .share(address: "smb://host/s", subpath: ""))
    #expect(later.root(of: Source(id: 1, draft: draft))?.path == "/Volumes/s-1")
  }
  @Test func startupDiskGetsDefaultExcludes() throws {
    let startup = identifier(volume("/", uuid: "DATA", name: "Macintosh HD"))

    let disk = try startup.draft(for: URL(filePath: "/"))
    let folder = try startup.draft(for: URL(filePath: "/Applications"))

    #expect(disk.kind == .disk)
    #expect(disk.name == "Macintosh HD")
    #expect(disk.excludes == ["/System", "/private", "/Volumes", "Caches"])
    #expect(folder.excludes == [])
  }
  @Test func volumeWithoutUUIDMatchesNameAndCapacity() throws {
    let stick = try makeVolumeRoot(["a/": 0])
    defer { remove(stick) }
    let known = identifier(volume(stick, name: "STICK", capacity: 64))
    let source = Source(id: 1, draft: try known.draft(for: stick.appending(path: "a")))

    let later = identifier(
      volume("/Volumes/uuid", uuid: "U1", name: "STICK", capacity: 64),
      volume("/Volumes/bigger", name: "STICK", capacity: 128),
      volume("/Volumes/renamed", name: "OTHER", capacity: 64),
      volume("/Volumes/STICK", name: "STICK", capacity: 64))

    #expect(source.identity == .unnamedVolume(name: "STICK", capacity: 64, subpath: "a"))
    #expect(later.root(of: source)?.path == "/Volumes/STICK/a")
    #expect(later.needsConfirmation(source))
    var named = source
    named.identity = .volume(uuid: "U1", subpath: "a")
    #expect(!later.needsConfirmation(named))
  }
  /// The user confirmed a disk without UUID. The confirm step checks again that the
  /// volume of that name and capacity is still mounted at the shown folder.
  @Test func confirmsTheVolumeThatItCanResolveToTheShownFolder() throws {
    let source = Source(id: 1, draft: unnamedDraft())
    let shown = URL(filePath: "/Volumes/STICK", directoryHint: .isDirectory)
    let same = volume("/Volumes/STICK", name: "STICK", capacity: 64)

    let checked = identifier(volume("/Volumes/uuid", uuid: "U1"))
    #expect(checked.confirmsShownRoot(of: source, shownRoot: shown, mounted: [same]))
    #expect(!checked.confirmsShownRoot(of: source, shownRoot: shown, mounted: []))
    #expect(
      !checked.confirmsShownRoot(
        of: source, shownRoot: shown, mounted: [volume("/Volumes/STICK", name: "STICK", capacity: 128)]))
  }

  /// The user unplugged the stick that Shelfmark showed and plugged one of the same
  /// name and capacity in its place. The new stick can mount at another mount point.
  @Test func rejectsAVolumeThatMountsAgainAtAnotherFolder() throws {
    let source = Source(id: 1, draft: unnamedDraft())
    let shown = URL(filePath: "/Volumes/STICK", directoryHint: .isDirectory)
    let moved = identifier(volume("/Volumes/STICK 1", name: "STICK", capacity: 64))

    #expect(
      !moved.confirmsShownRoot(of: source, shownRoot: shown, mounted: [
        volume("/Volumes/STICK 1", name: "STICK", capacity: 64),
      ]))
  }

  @Test func keepsTheNameBytesOfTheDisk() throws {
    let disk = try makeVolumeRoot([:])
    defer { remove(disk) }
    // This name is in NFC. `URL.appending` changes it to NFD.
    let name = "caf\u{E9}"
    #expect(mkdir(disk.path + "/" + name, 0o755) == 0)
    let known = identifier(volume(disk, uuid: "U1"))
    let folder = URL(filePath: disk.path + "/" + name)

    let source = Source(id: 1, draft: try known.draft(for: folder))
    let root = try #require(known.root(of: source))

    guard case .volume(_, let subpath) = source.identity else {
      Issue.record("Expected a volume identity")
      return
    }
    #expect(Array(subpath.utf8) == Array(name.utf8))
    #expect(Array(root.path.utf8) == Array((disk.path + "/" + name).utf8))
  }
  @Test func usesTheInnermostMountPoint() throws {
    let disk = try makeVolumeRoot(["mnt/inner/a/": 0])
    defer { remove(disk) }
    let inner = disk.appending(path: "mnt/inner")
    let known = identifier(
      volume("/", uuid: "SYSTEM"), volume(inner, uuid: "INNER"), volume(disk, uuid: "OUTER"))

    let draft = try known.draft(for: inner.appending(path: "a"))

    #expect(draft.identity == .volume(uuid: "INNER", subpath: "a"))
  }

  /// On the startup disk, two paths give the same folder. The identity must not change.
  @Test func resolvesFirmlinksAndSymbolicLinks() throws {
    let startup = identifier(volume("/", uuid: "DATA"))

    let firmlink = try startup.draft(for: URL(filePath: "/System/Volumes/Data/Users"))
    let link = try startup.draft(for: URL(filePath: "/tmp"))

    #expect(firmlink.identity == .volume(uuid: "DATA", subpath: "Users"))
    #expect(link.identity == .volume(uuid: "DATA", subpath: "private/tmp"))
  }

  @Test func refusesAFolderThatItCannotLocate() throws {
    let disk = try makeVolumeRoot([:])
    defer { remove(disk) }

    #expect(throws: SourceIdentifierError.folderNotFound) {
      try identifier(volume("/", uuid: "DATA")).draft(for: disk.appending(path: "gone"))
    }
    #expect(throws: SourceIdentifierError.volumeNotFound) {
      try identifier(volume("/Volumes/Other", uuid: "U1")).draft(for: disk)
    }
  }

  /// This test reads the volumes of this Mac. It does not change them.
  @Test func systemVolumesLocateAFolderOnTheStartupDisk() throws {
    let folder = try makeVolumeRoot([:])
    defer { remove(folder) }
    let system = SourceIdentifier(volumes: SystemVolumeProvider())

    let draft = try system.draft(for: folder)
    let source = Source(id: 1, draft: draft)

    let startup = SystemVolumeProvider().mountedVolumes().first { $0.root.path == "/" }
    #expect(draft.kind == .folder)
    #expect(
      draft.identity
        == .volume(uuid: try #require(startup?.uuid), subpath: String(folder.path.dropFirst())))
    #expect(system.root(of: source)?.path == folder.path)
    #expect(try #require(draft.capacity) > 0)
  }
}

private struct FakeVolumes: VolumeProvider {
  let volumes: [VolumeInfo]

  func mountedVolumes() -> [VolumeInfo] { volumes }
}

private func identifier(_ volumes: VolumeInfo...) -> SourceIdentifier {
  SourceIdentifier(volumes: FakeVolumes(volumes: volumes))
}

private func volume(
  _ root: URL, uuid: String? = nil, name: String = "Disk", capacity: Int64 = 1000,
  isLocal: Bool = true, remountURL: URL? = nil
) -> VolumeInfo {
  VolumeInfo(
    root: root, uuid: uuid, name: name, capacity: capacity, freeSpace: capacity / 2,
    isLocal: isLocal, remountURL: remountURL)
}

private func volume(
  _ path: String, uuid: String? = nil, name: String = "Disk", capacity: Int64 = 1000,
  isLocal: Bool = true, remountURL: URL? = nil
) -> VolumeInfo {
  volume(
    URL(filePath: path, directoryHint: .isDirectory), uuid: uuid, name: name, capacity: capacity,
    isLocal: isLocal, remountURL: remountURL)
}

/// The data of a source that the app knows from a disk without UUID.
private func unnamedDraft() -> SourceDraft {
  SourceDraft(
    kind: .disk, name: "STICK", identity: .unnamedVolume(name: "STICK", capacity: 64, subpath: ""),
    capacity: 64, freeSpace: 32, excludes: [], previewsEnabled: true)
}

/// Makes a temporary folder that a fake volume can use as its mount point.
///
/// The path has no symbolic links, because a real mount point has none.
private func makeVolumeRoot(_ paths: [String: Int]) throws -> URL {
  let tree = try makeTree(paths)
  let real = try #require(realpath(tree.path, nil))
  defer { free(real) }
  return URL(filePath: String(cString: real), directoryHint: .isDirectory)
}

private func remove(_ folder: URL) {
  try? FileManager.default.removeItem(at: folder)
}
