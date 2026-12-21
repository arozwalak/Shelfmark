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
  /// An exclude that starts with `/` is a folder path from the root, and may hold the
  /// wildcards `*` and `?`. All other excludes are names at any depth, again with
  /// optional wildcards. A wildcard never spans the `/` of a path.
  /// A glob line excludes folders and files. A plain line excludes folders only.
  /// With `skipHidden`, an item whose name starts with a dot is dropped with its subtree.
  /// The hidden check runs before the excludes, so an exclude cannot keep a hidden item.
  /// An error from `visit` stops the walk and goes to the caller.
  func walk(
    root: URL, excludes: [String], skipHidden: Bool, visit: (WalkEvent) throws -> Void
  ) throws
}

public enum SourceKind: String, Codable, Sendable {
  case disk, networkShare, folder
}

/// The data that identifies a source again after a new mount.
public enum SourceIdentity: Codable, Equatable, Sendable {
  case volume(uuid: String, subpath: String)
  case share(address: String, subpath: String)
  case unnamedVolume(name: String, capacity: Int64, subpath: String)
}

/// A source that is not yet in the catalog.
public struct SourceDraft: Sendable {
  public var kind: SourceKind
  public var name: String
  public var identity: SourceIdentity
  public var capacity, freeSpace: Int64?
  public var excludes: [String]
  public var previewsEnabled: Bool
  /// Tells if the scan drops the items whose name starts with a dot.
  public var skipHidden: Bool
  /// Opaque data that the app stores, for example a security-scoped bookmark.
  public var bookmark: Data?

  public init(
    kind: SourceKind, name: String, identity: SourceIdentity,
    capacity: Int64? = nil, freeSpace: Int64? = nil,
    excludes: [String] = [], previewsEnabled: Bool = true, skipHidden: Bool = false,
    bookmark: Data? = nil
  ) {
    self.kind = kind
    self.name = name
    self.identity = identity
    self.capacity = capacity
    self.freeSpace = freeSpace
    self.excludes = excludes
    self.previewsEnabled = previewsEnabled
    self.skipHidden = skipHidden
    self.bookmark = bookmark
  }
}

/// A source in the catalog.
public struct Source: Sendable, Identifiable, Equatable {
  public let id: Int64
  public var kind: SourceKind
  public var name: String
  public var identity: SourceIdentity
  public var capacity, freeSpace: Int64?
  public var excludes: [String]
  public var previewsEnabled: Bool
  /// Tells if the scan of this source drops the items whose name starts with a dot.
  public var skipHidden: Bool
  /// The time when the last scan finished.
  public var lastScan: Date?
  /// Opaque data that the app stores, for example a security-scoped bookmark.
  public var bookmark: Data?

  public init(id: Int64, draft: SourceDraft, lastScan: Date? = nil) {
    self.id = id
    self.kind = draft.kind
    self.name = draft.name
    self.identity = draft.identity
    self.capacity = draft.capacity
    self.freeSpace = draft.freeSpace
    self.excludes = draft.excludes
    self.previewsEnabled = draft.previewsEnabled
    self.skipHidden = draft.skipHidden
    self.lastScan = lastScan
    self.bookmark = draft.bookmark
  }
}

/// One item that a scan adds to the catalog.
public struct NewEntry: Sendable {
  public var walked: WalkedEntry
  public var fingerprint: Data?
  public var previewKey: String?

  public init(walked: WalkedEntry, fingerprint: Data? = nil, previewKey: String? = nil) {
    self.walked = walked
    self.fingerprint = fingerprint
    self.previewKey = previewKey
  }
}

public enum TypeGroup: String, CaseIterable, Sendable {
  case image, video, audio, document, archive, other
}

/// One file or folder in the catalog.
public struct Entry: Sendable, Identifiable {
  public let id: Int64
  public let sourceID: Int64
  /// The ID of the parent folder. It is nil for an item in the source root.
  public let parentID: Int64?
  public let name: String
  public let isFolder: Bool
  /// The size in bytes. The size of a folder is the sum of its contents.
  public let size: Int64
  public let created, modified: Date?
  /// The extension of the name, in NFC and lowercase.
  public let ext: String
  public let typeGroup: TypeGroup
  public let fileID: UInt64?
  public let fingerprint: Data?
  public let previewKey: String?
}

/// The data of a file from the last finished scan.
public struct PreviousFile: Sendable {
  public var size: Int64
  public var modified: Date?
  public var fingerprint: Data?
  public var previewKey: String?

  public init(size: Int64, modified: Date?, fingerprint: Data?, previewKey: String?) {
    self.size = size
    self.modified = modified
    self.fingerprint = fingerprint
    self.previewKey = previewKey
  }
}

public enum CatalogError: Error, Equatable {
  /// The scan does not exist, or it is already the live scan.
  case scanNotStaged
  /// The scan has no folder at the necessary path.
  case folderNotFound
  /// A stored value is not valid.
  case badData
}

public protocol SourceRegistry: Sendable {
  func addSource(_ draft: SourceDraft) throws -> Source
  func sources() throws -> [Source]
  /// Saves the settings of a source. It does not change `lastScan`.
  /// The write replaces the bookmark too: save only a source that you read again.
  func update(_ source: Source) throws
  /// Removes the catalog data of a source. It does not change the source itself.
  func removeSource(_ id: Int64) throws
  /// Writes only the bookmark of a source. A nil `data` removes the bookmark.
  func setBookmark(_ data: Data?, sourceID: Int64) throws
  /// Gives the bookmark of a source. It is nil when the source is unknown or has none.
  func bookmark(ofSource sourceID: Int64) throws -> Data?
}

/// Writes a scan. The data of a scan is not visible before `finishScan`.
public protocol ScanWriter: Sendable {
  func beginScan(sourceID: Int64) throws -> Int64
  /// Adds entries to a scan. A folder must come before its contents.
  func append(_ entries: [NewEntry], scanID: Int64) throws
  /// Records the relative paths of the subfolders that this scan cannot read.
  ///
  /// `finishScan` keeps the rows of the last readable scan of each recorded path.
  func markUnreadable(_ paths: [String], scanID: Int64) throws
  /// Makes the scan the live data of its source.
  func finishScan(_ scanID: Int64) throws
  /// Removes a scan that is not finished. It does not remove the live scan.
  func discardScan(_ scanID: Int64) throws
  /// Gives the files of one folder in the live scan. The key is the UTF-8 bytes of the name.
  ///
  /// `folderPath` is relative to the source root. The path of the root is empty.
  func previousChildren(sourceID: Int64, folderPath: String) throws -> [Data: PreviousFile]
}

/// The order of the folder view of the browse screen.
public enum ChildOrder: String, Sendable {
  case name
  case sizeDescending
}

public extension ChildOrder {
  static let storageKey = "childOrder"
}

public protocol CatalogBrowser: Sendable {
  /// Gives the items of one folder in the live scan. A nil `parentID` is the source root.
  func children(sourceID: Int64, parentID: Int64?, order: ChildOrder) throws -> [Entry]
  /// Gives the preview keys that the live scans use.
  func previewKeys() throws -> Set<String>
  /// Gives the path of one entry from its source root, for example `a/b/c.txt`.
  func path(of entry: Entry) throws -> String
}

/// Writes the catalog database to a file that a reader opens at another place.
public protocol CatalogExporter: Sendable {
  /// Writes a snapshot of the live data of the catalog to `url`.
  func export(to url: URL) throws
}

/// Ends the work with the catalog. The catalog does not answer after `close`.
public protocol CatalogCloser: Sendable {
  func close() throws
}
