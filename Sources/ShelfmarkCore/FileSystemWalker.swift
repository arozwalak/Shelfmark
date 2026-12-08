import Foundation

/// Walks a folder tree on a mounted file system.
public struct FileSystemWalker: FileWalker {
  private let isMountPoint: @Sendable (URL) -> Bool

  public init(
    isMountPoint: @escaping @Sendable (URL) -> Bool = FileSystemWalker.isSystemMountPoint
  ) {
    self.isMountPoint = isMountPoint
  }

  /// Tells if a different volume is mounted at `folder`.
  ///
  /// Do not compare volume identifiers here. On the startup disk, `/Users` is a firmlink to
  /// a different APFS volume, and the walk must read it.
  public static func isSystemMountPoint(_ folder: URL) -> Bool {
    (try? folder.resourceValues(forKeys: [.isVolumeKey]))?.isVolume == true
  }

  public func walk(root: URL, excludes: [String], visit: (WalkEvent) throws -> Void) throws {
    guard let names = try? FileManager.default.contentsOfDirectory(atPath: root.path) else {
      throw WalkError.rootUnreadable
    }
    try walk(names, in: root, prefix: "", excludes: Set(excludes), visit: visit)
  }

  private func walk(
    _ names: [String], in folder: URL, prefix: String, excludes: Set<String>,
    visit: (WalkEvent) throws -> Void
  ) throws {
    for name in names {
      // The pool releases the Foundation objects of each item during a long walk.
      try autoreleasepool {
        let path = prefix + name
        let url = folder.appending(path: name)
        var info = stat()
        guard lstat(url.path, &info) == 0 else {
          // An item that was removed during the walk is not an error.
          if errno != ENOENT { try visit(.unreadable(path)) }
          return
        }
        var entry = entry(path: path, name: name, info: info)
        guard entry.isFolder else {
          try visit(.entry(entry))
          return
        }
        if excludes.contains(name) || excludes.contains("/" + path) || isMountPoint(url) {
          return
        }
        entry.isPackage = (try? url.resourceValues(forKeys: [.isPackageKey]))?.isPackage == true
        try visit(.entry(entry))
        guard let children = try? FileManager.default.contentsOfDirectory(atPath: url.path)
        else {
          try visit(.unreadable(path))
          return
        }
        try walk(children, in: url, prefix: path + "/", excludes: excludes, visit: visit)
      }
    }
  }

  private func entry(path: String, name: String, info: stat) -> WalkedEntry {
    let type = info.st_mode & S_IFMT
    return WalkedEntry(
      relativePath: path,
      name: name,
      isFolder: type == S_IFDIR,
      isSymlink: type == S_IFLNK,
      isDataless: info.st_flags & UInt32(SF_DATALESS) != 0,
      size: type == S_IFDIR ? 0 : info.st_size,
      created: date(info.st_birthtimespec),
      modified: date(info.st_mtimespec),
      fileID: info.st_ino
    )
  }

  private func date(_ time: timespec) -> Date {
    Date(timeIntervalSince1970: TimeInterval(time.tv_sec) + TimeInterval(time.tv_nsec) / 1e9)
  }
}
