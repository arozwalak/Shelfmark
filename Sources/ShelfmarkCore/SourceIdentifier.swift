import Foundation

/// The data of one mounted volume.
public struct VolumeInfo: Sendable, Equatable {
  /// The mount point.
  public var root: URL
  public var uuid: String?
  public var name: String
  public var capacity, freeSpace: Int64
  public var isLocal: Bool
  /// The address that mounts a network volume again.
  public var remountURL: URL?

  public init(
    root: URL, uuid: String?, name: String, capacity: Int64, freeSpace: Int64,
    isLocal: Bool, remountURL: URL?
  ) {
    self.root = root
    self.uuid = uuid
    self.name = name
    self.capacity = capacity
    self.freeSpace = freeSpace
    self.isLocal = isLocal
    self.remountURL = remountURL
  }
}

public protocol VolumeProvider: Sendable {
  func mountedVolumes() -> [VolumeInfo]
}

/// Gives the mounted volumes of this Mac.
public struct SystemVolumeProvider: VolumeProvider {
  private static let keys: Set<URLResourceKey> = [
    .volumeUUIDStringKey, .volumeNameKey, .volumeTotalCapacityKey, .volumeAvailableCapacityKey,
    .volumeIsLocalKey, .volumeURLForRemountingKey,
  ]

  public init() {}

  /// Includes hidden volumes. If not, a folder on a hidden volume gets the identity of `/`.
  ///
  /// The startup disk is a system volume and a data volume. The system gives them as one volume
  /// at `/`, with the UUID of the data volume. This is not the UUID of the system snapshot,
  /// which changes with each update of macOS.
  public func mountedVolumes() -> [VolumeInfo] {
    let urls = FileManager.default.mountedVolumeURLs(
      includingResourceValuesForKeys: Array(Self.keys), options: [])
    return (urls ?? []).compactMap { url in
      guard let values = try? url.resourceValues(forKeys: Self.keys) else { return nil }
      return VolumeInfo(
        root: url,
        uuid: values.volumeUUIDString,
        name: values.volumeName ?? url.lastPathComponent,
        capacity: Int64(values.volumeTotalCapacity ?? 0),
        freeSpace: Int64(values.volumeAvailableCapacity ?? 0),
        isLocal: values.volumeIsLocal ?? true,
        remountURL: values.volumeURLForRemounting)
    }
  }
}

public enum SourceIdentifierError: Error, Equatable {
  case folderNotFound
  /// No mounted volume contains the folder.
  case volumeNotFound
  /// The volume to scan is not the volume that the user confirmed.
  case volumeChanged
}

/// Tells which source a folder is, and where a source is now.
public struct SourceIdentifier: Sendable {
  /// System folders and caches of the startup disk.
  private static let startupDiskExcludes = ["/System", "/private", "/Volumes", "Caches"]

  private let volumes: any VolumeProvider

  public init(volumes: any VolumeProvider) {
    self.volumes = volumes
  }

  /// Makes the data of a new source from a folder on a mounted volume.
  public func draft(for folder: URL) throws -> SourceDraft {
    let path = try canonicalPath(folder)
    let parts = components(path)
    guard
      let volume = volumes.mountedVolumes()
        .filter({ parts.starts(with: components($0.root.path)) })
        .max(by: { components($0.root.path).count < components($1.root.path).count })
    else { throw SourceIdentifierError.volumeNotFound }
    let subpath = parts.dropFirst(components(volume.root.path).count).joined(separator: "/")
    let isVolumeRoot = subpath.isEmpty
    let kind: SourceKind = !isVolumeRoot ? .folder : volume.isLocal ? .disk : .networkShare
    return SourceDraft(
      kind: kind, name: isVolumeRoot ? volume.name : String(parts.last ?? ""),
      identity: identity(volume, subpath: subpath),
      capacity: volume.capacity, freeSpace: volume.freeSpace,
      excludes: isVolumeRoot && volume.root.path == "/" ? Self.startupDiskExcludes : [])
  }

  /// Gives the current folder of a source. It gives nil if the source is offline.
  public func root(of source: Source) -> URL? {
    root(of: source, mounted: volumes.mountedVolumes())
  }

  /// Gives the current folder of a source among `mounted`. It gives nil if the source
  /// is offline.
  func root(of source: Source, mounted: [VolumeInfo]) -> URL? {
    let found: (volume: VolumeInfo?, subpath: String)
    switch source.identity {
    case .volume(let uuid, let subpath):
      found = (mounted.first { $0.uuid == uuid }, subpath)
    case .share(let address, let subpath):
      found = (mounted.first { shareAddress($0) == address }, subpath)
    case .unnamedVolume(let name, let capacity, let subpath):
      // A volume with a UUID is not the volume that had no UUID.
      let match = mounted.first { $0.uuid == nil && $0.name == name && $0.capacity == capacity }
      found = (match, subpath)
    }
    guard let volume = found.volume else { return nil }
    if found.subpath.isEmpty { return volume.root }
    let mountPoint = components(volume.root.path).map { "/" + $0 }.joined()
    return byteExactURL(mountPoint + "/" + found.subpath, isDirectory: true)
  }

  /// Tells if the user must confirm that the volume of `root(of:)` is the correct one.
  public func needsConfirmation(_ source: Source) -> Bool {
    if case .unnamedVolume = source.identity { true } else { false }
  }

  /// Tells if the volume to scan is still the volume that the user confirmed.
  ///
  /// The user confirms the name and the capacity of a disk without UUID. This function
  /// resolves the source among `mounted` again. It gives true only when the resolution
  /// finds the same folder as the user saw. The check runs at the confirm step, so a
  /// disk that left the Mac cannot stand in for the disk that the user confirmed.
  public func confirmsShownRoot(
    of source: Source, shownRoot: URL, mounted: [VolumeInfo]
  ) -> Bool {
    guard let root = root(of: source, mounted: mounted), root == shownRoot else { return false }
    return true
  }

  private func identity(_ volume: VolumeInfo, subpath: String) -> SourceIdentity {
    if let address = shareAddress(volume) {
      return .share(address: address, subpath: subpath)
    }
    if let uuid = volume.uuid {
      return .volume(uuid: uuid, subpath: subpath)
    }
    return .unnamedVolume(name: volume.name, capacity: volume.capacity, subpath: subpath)
  }

  /// Gives the address of a network volume without the user name and the password.
  ///
  /// Do not return the initial address if this function cannot parse it. It can contain a password.
  private func shareAddress(_ volume: VolumeInfo) -> String? {
    guard !volume.isLocal, let url = volume.remountURL,
      var address = URLComponents(url: url, resolvingAgainstBaseURL: true)
    else { return nil }
    address.user = nil
    address.password = nil
    address.query = nil
    address.fragment = nil
    // The scheme and the host name are not case-sensitive. The path can be case-sensitive.
    address.scheme = address.scheme?.lowercased()
    address.encodedHost = address.encodedHost?.lowercased()
    while address.path.hasSuffix("/") {
      address.path.removeLast()
    }
    return address.string
  }

  private func components(_ path: String) -> [Substring] {
    path.split(separator: "/")
  }
}

/// Gives the path without symbolic links and firmlinks, with the name bytes of the disk.
func canonicalPath(_ folder: URL) throws -> String {
  guard let real = realpath(folder.path, nil) else {
    throw SourceIdentifierError.folderNotFound
  }
  defer { free(real) }
  // `realpath` keeps a firmlink path such as `/System/Volumes/Data/Users`.
  let url = byteExactURL(String(cString: real), isDirectory: true)
  let values = try? url.resourceValues(forKeys: [.canonicalPathKey])
  return values?.canonicalPath ?? String(cString: real)
}
