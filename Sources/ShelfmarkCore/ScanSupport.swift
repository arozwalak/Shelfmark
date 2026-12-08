import Foundation
import Synchronization

extension SourceIdentifier {
  /// Gives the folder of a source only if the folder is there now.
  ///
  /// `root(of:)` can give a folder that a user removed from a mounted volume.
  public func connectedRoot(of source: Source) -> URL? {
    guard let root = root(of: source) else { return nil }
    var isFolder: ObjCBool = false
    let exists = FileManager.default.fileExists(atPath: root.path, isDirectory: &isFolder)
    return exists && isFolder.boolValue ? root : nil
  }
}

extension Source {
  /// Gives a copy of the source that does not scan `folder`.
  ///
  /// The copy is the same as the source if `root` does not contain `folder`.
  /// Do not save the copy. The new exclude applies to one scan.
  public func excluding(_ folder: URL, under root: URL) -> Source {
    guard let folderPath = try? canonicalPath(folder), let rootPath = try? canonicalPath(root)
    else { return self }
    let parts = folderPath.split(separator: "/")
    let rootParts = rootPath.split(separator: "/")
    guard parts.count > rootParts.count, parts.starts(with: rootParts) else { return self }
    var copy = self
    copy.excludes.append("/" + parts.dropFirst(rootParts.count).joined(separator: "/"))
    return copy
  }
}

/// Lets one call pass in each time interval. It is safe to use from all threads.
public final class Throttle: Sendable {
  private let interval: Duration
  private let now: @Sendable () -> ContinuousClock.Instant
  private let last = Mutex<ContinuousClock.Instant?>(nil)

  public init(
    interval: Duration,
    now: @escaping @Sendable () -> ContinuousClock.Instant = { ContinuousClock.now }
  ) {
    self.interval = interval
    self.now = now
  }

  /// Tells if the interval since the last call that passed is complete.
  public func passes() -> Bool {
    let time = now()
    return last.withLock { last in
      if let last, last.duration(to: time) < interval { return false }
      last = time
      return true
    }
  }
}
