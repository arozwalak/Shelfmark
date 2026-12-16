import Foundation

/// Tells if an exclude line uses the glob wildcards `*` or `?`.
public func isGlob(_ line: String) -> Bool {
  line.contains("*") || line.contains("?")
}

/// One compiled exclude pattern.
public struct ExcludePattern: Sendable {
  private let line: String
  private let regex: NSRegularExpression?

  /// Compiles one exclude line: a name, a `/`-rooted path, or a glob.
  public init(_ line: String) {
    self.line = line
    // The translation escapes each literal, so every pattern is valid today.
    // If a future syntax change makes a pattern invalid, the line falls back
    // to the plain-line rule instead of crashing the walk.
    regex = isGlob(line)
      ? try? NSRegularExpression(pattern: ExcludePattern.regularExpression(line))
      : nil
  }

  /// Tells if a folder named `name` at `relativePath` is excluded.
  public func matches(name: String, relativePath: String) -> Bool {
    guard let regex else {
      return line == name || line == "/" + relativePath
    }
    let target = matchTarget(name: name, relativePath: relativePath)
    return regex.firstMatch(in: target, range: NSRange(target.startIndex..., in: target)) != nil
  }

  /// Tells if a FILE named `name` at `relativePath` is excluded.
  /// A glob line excludes files too. A plain line excludes folders only.
  public func excludesFile(name: String, relativePath: String) -> Bool {
    guard let regex else { return false }
    let target = matchTarget(name: name, relativePath: relativePath)
    return regex.firstMatch(in: target, range: NSRange(target.startIndex..., in: target)) != nil
  }

  /// The string that the glob is tested against.
  private func matchTarget(name: String, relativePath: String) -> String {
    // A `/`-pattern anchors at the root, so the path keeps the separator.
    let target = line.hasPrefix("/") ? "/" + relativePath : name
    // Some file systems store names in decomposed form. Compare the composed form.
    return target.precomposedStringWithCanonicalMapping
  }

  private static func regularExpression(_ pattern: String) -> String {
    var parts = ["^"]
    for scalar in pattern.unicodeScalars {
      switch scalar {
      case "*": parts.append("[^/]*")
      case "?": parts.append("[^/]")
      default: parts.append(NSRegularExpression.escapedPattern(for: String(scalar)))
      }
    }
    parts.append("$")
    return parts.joined()
  }
}

/// Walks a folder tree on a mounted file system.
public struct FileSystemWalker: FileWalker {
  private let isMountPoint: @Sendable (URL) -> Bool
  private let listFolder: @Sendable (String) -> [String]?
  private let status: @Sendable (String) -> Result<stat, POSIXError>

  public init(
    isMountPoint: @escaping @Sendable (URL) -> Bool = FileSystemWalker.isSystemMountPoint
  ) {
    self.init(
      isMountPoint: isMountPoint,
      listFolder: FileSystemWalker.systemList,
      status: FileSystemWalker.systemStatus)
  }

  /// Tests use this initializer to see the paths that go to the system.
  init(
    isMountPoint: @escaping @Sendable (URL) -> Bool,
    listFolder: @escaping @Sendable (String) -> [String]?,
    status: @escaping @Sendable (String) -> Result<stat, POSIXError>
  ) {
    self.isMountPoint = isMountPoint
    self.listFolder = listFolder
    self.status = status
  }

  /// Gives the names in the folder at `path`, or nil if the folder cannot be read.
  static func systemList(_ path: String) -> [String]? {
    try? FileManager.default.contentsOfDirectory(atPath: path)
  }

  /// Gives the `lstat` data of the item at `path`.
  static func systemStatus(_ path: String) -> Result<stat, POSIXError> {
    var info = stat()
    guard lstat(path, &info) == 0 else {
      return .failure(POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO))
    }
    return .success(info)
  }

  /// Tells if a different volume is mounted at `folder`.
  ///
  /// Do not compare volume identifiers here. On the startup disk, `/Users` is a firmlink to
  /// a different APFS volume, and the walk must read it.
  public static func isSystemMountPoint(_ folder: URL) -> Bool {
    (try? folder.resourceValues(forKeys: [.isVolumeKey]))?.isVolume == true
  }

  public func walk(
    root: URL, excludes: [String], skipHidden: Bool, visit: (WalkEvent) throws -> Void
  ) throws {
    guard let names = listFolder(root.path) else {
      throw WalkError.rootUnreadable
    }
    try walk(
      names, in: root, at: root.path, prefix: "", patterns: excludes.map(ExcludePattern.init),
      skipHidden: skipHidden, visit: visit)
  }

  private func walk(
    _ names: [String], in folder: URL, at folderPath: String, prefix: String,
    patterns: [ExcludePattern], skipHidden: Bool, visit: (WalkEvent) throws -> Void
  ) throws {
    for name in names {
      // The pool releases the Foundation objects of each item during a long walk.
      try autoreleasepool {
        // A pruned folder skips its whole subtree, so drop a hidden item first.
        if skipHidden, name.hasPrefix(".") { return }
        let path = prefix + name
        let url = folder.appending(path: name)
        // Give the system this string, not `url.path`. A URL changes the bytes of some names.
        let itemPath = folderPath + "/" + name
        let info: stat
        switch status(itemPath) {
        case .success(let found):
          info = found
        case .failure(let error):
          // An item that was removed during the walk is not an error.
          if error.code != .ENOENT { try visit(.unreadable(path)) }
          return
        }
        var entry = entry(path: path, name: name, info: info)
        guard entry.isFolder else {
          // A glob line excludes a file too. A plain line excludes folders only.
          if patterns.contains(where: { $0.excludesFile(name: name, relativePath: path) }) {
            return
          }
          try visit(.entry(entry))
          return
        }
        if patterns.contains(where: { $0.matches(name: name, relativePath: path) })
          || isMountPoint(url)
        {
          return
        }
        entry.isPackage = (try? url.resourceValues(forKeys: [.isPackageKey]))?.isPackage == true
        try visit(.entry(entry))
        guard let children = listFolder(itemPath) else {
          try visit(.unreadable(path))
          return
        }
        try walk(
          children, in: url, at: itemPath, prefix: path + "/", patterns: patterns,
          skipHidden: skipHidden, visit: visit)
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
