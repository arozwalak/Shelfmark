import Foundation

/// One item that a walk finds under a root.
public struct WalkedEntry: Sendable, Equatable {
  /// The path from the root, for example `a/b.txt`. It has no leading slash.
  public var relativePath: String
  public var name: String
  public var isFolder, isSymlink, isPackage, isDataless: Bool
  /// The logical size in bytes. The size of a folder is 0.
  public var size: Int64
  public var created, modified: Date?
  public var fileID: UInt64?

  public init(
    relativePath: String, name: String,
    isFolder: Bool = false, isSymlink: Bool = false,
    isPackage: Bool = false, isDataless: Bool = false,
    size: Int64 = 0, created: Date? = nil, modified: Date? = nil, fileID: UInt64? = nil
  ) {
    self.relativePath = relativePath
    self.name = name
    self.isFolder = isFolder
    self.isSymlink = isSymlink
    self.isPackage = isPackage
    self.isDataless = isDataless
    self.size = size
    self.created = created
    self.modified = modified
    self.fileID = fileID
  }
}

public enum WalkEvent: Sendable {
  case entry(WalkedEntry)
  /// The relative path of an item that the walk cannot read.
  case unreadable(String)
}

public enum WalkError: Error {
  case rootUnreadable
}

/// Reads a source tree. It never changes the source.
public protocol FileWalker: Sendable {
  /// Visits all items below `root`. A folder is visited before its contents.
  ///
  /// An exclude that starts with `/` is a folder path from the root.
  /// All other excludes are folder names at any depth.
  /// An error from `visit` stops the walk and goes to the caller.
  func walk(root: URL, excludes: [String], visit: (WalkEvent) throws -> Void) throws
}
