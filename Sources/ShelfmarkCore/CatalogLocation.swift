import Foundation

/// The reason why a folder cannot hold the catalog.
public enum LocationError: Error, Equatable {
  /// The folder is on a network volume. The catalog can go offline there.
  case networkVolume
  /// The folder has content. The move copies into an empty folder only.
  case notEmpty
  /// The URL is the catalog folder, or a file or folder in it.
  case insideCatalog
}

/// The move found two different copies of a file. It never publishes data of this kind.
public enum MoveError: Error {
  case verificationFailed
}

/// The name of the database file in the catalog folder.
private let databaseName = "catalog.sqlite"
/// The sidecar files of a WAL database.
private let databaseSidecars = ["catalog.sqlite-wal", "catalog.sqlite-shm"]

/// Tells if the folder `url` can hold the catalog.
///
/// The volume of the folder must be a local volume, and the folder must be empty.
/// A missing folder is empty; the move creates it.
public func validateCatalogFolder(_ url: URL, volumes: any VolumeProvider) throws {
  let parts = url.path.split(separator: "/")
  let deepest = volumes.mountedVolumes()
    .filter { parts.starts(with: $0.root.path.split(separator: "/")) }
    .max { $0.root.path.split(separator: "/").count < $1.root.path.split(separator: "/").count }
  // No volume contains the folder. The checks cannot tell anything about it.
  guard let volume = deepest else { return }
  guard volume.isLocal else { throw LocationError.networkVolume }
  guard isEmptyFolder(url) else { throw LocationError.notEmpty }
}

/// Tells if the folder holds nothing, or does not exist.
private func isEmptyFolder(_ url: URL) -> Bool {
  // Invisible files, such as `.DS_Store`, are content too.
  guard let names = try? FileManager.default.contentsOfDirectory(atPath: url.path) else {
    return true
  }
  return names.isEmpty
}

/// Tells if `url` is a safe place to write an export of the catalog.
///
/// The export must not go into the catalog folder, and not onto the database file of
/// the catalog: an export with the name `catalog.sqlite` there destroys the database.
public func validateExportTarget(_ url: URL, catalogFolder: URL) throws {
  // The links can show a different path of the same folder, as `/var` for `/private/var`.
  let target = url.resolvingSymlinksInPath().path
  let folder = catalogFolder.resolvingSymlinksInPath().path
  guard target != folder, !target.hasPrefix(folder + "/") else {
    throw LocationError.insideCatalog
  }
}

/// Copies the catalog folder `from` to the folder `to`, and then removes `from`.
///
/// The copy first goes to a staging folder in `to`. The staging copy goes through a
/// file-by-file check. Only then do the files move into `to`, `persist` runs, and
/// `from` goes away. `persist` records the new location, so the app reads the copy of
/// `to` at its next launch even before the removal of `from` starts.
///
/// A failure before the move into `to` leaves `to` empty and `from` unchanged. A
/// failure of `persist` leaves `from` as the complete catalog and the verified copy
/// in `to`. A failure in the removal of `from` cannot lose data: the verified copy
/// is in `to`.
public func moveCatalog(from: URL, to: URL, persist: () throws -> Void = {}) throws {
  let files = FileManager.default
  try files.createDirectory(at: to, withIntermediateDirectories: true)
  let staging = to.appending(
    path: ".shelfmark-move-\(UUID().uuidString)", directoryHint: .isDirectory)
  do {
    try files.createDirectory(at: staging, withIntermediateDirectories: false)
    try copyContents(of: from, into: staging)
    try verify(staging, against: from)
    try publish(from: staging, to: to)
    try files.removeItem(at: staging)
  } catch {
    // The staging folder holds a partial copy. Remove it and keep `from` unchanged.
    try? files.removeItem(at: staging)
    throw error
  }
  // The new location must be durable before the old folder goes away. A crash after
  // this point leaves a complete catalog at the recorded place.
  try persist()
  // The database goes last. A removal that fails here keeps the old catalog readable.
  try removeContents(of: from)
  try? files.removeItem(at: from)
}

/// Copies each item of `from` into `staging`.
private func copyContents(of from: URL, into staging: URL) throws {
  let items = try FileManager.default.contentsOfDirectory(at: from, includingPropertiesForKeys: [])
  for item in items {
    try FileManager.default.copyItem(at: item, to: staging.appending(path: item.lastPathComponent))
  }
}

/// Compares the copy with the original, file by file.
private func verify(_ copy: URL, against original: URL) throws {
  let copied = try inventory(of: copy)
  let source = try inventory(of: original)
  guard copied == source else { throw MoveError.verificationFailed }
  // The database file decides. Compare its bytes, not only its size.
  if copied.contains(where: { $0.path == databaseName }) {
    try compareBytes(
      of: copy.appending(path: databaseName), original: original.appending(path: databaseName))
  }
}

/// One file or folder of an inventory. The path is relative to the folder.
private struct Item: Hashable {
  var path: String
  var size: Int64
  var isFolder: Bool
}

/// Builds the set of all items under `folder`.
private func inventory(of folder: URL) throws -> Set<Item> {
  let keys: Set<URLResourceKey> = [.isDirectoryKey, .fileSizeKey]
  guard let enumerator = FileManager.default.enumerator(
    at: folder, includingPropertiesForKeys: Array(keys))
  else { throw MoveError.verificationFailed }
  var items: Set<Item> = []
  // The paths of the walk can start with the resolution of a symlink, as `/private/var`.
  let base = folder.standardizedFileURL.path
  for case let url as URL in enumerator {
    let values = try url.resourceValues(forKeys: keys)
    let path = url.standardizedFileURL.path
    guard path.hasPrefix(base + "/") else { throw MoveError.verificationFailed }
    items.insert(
      Item(path: String(path.dropFirst(base.count + 1)),
        size: Int64(values.fileSize ?? 0), isFolder: values.isDirectory ?? false))
  }
  return items
}

/// Compares two files byte by byte. The sizes must match first.
private func compareBytes(of copy: URL, original: URL) throws {
  let files = FileManager.default
  let size = try files.attributesOfItem(atPath: original.path)[.size] as? Int64 ?? -1
  guard size == (try files.attributesOfItem(atPath: copy.path)[.size] as? Int64 ?? -2) else {
    throw MoveError.verificationFailed
  }
  guard let source = try? FileHandle(forReadingFrom: original),
    let target = try? FileHandle(forReadingFrom: copy)
  else { throw MoveError.verificationFailed }
  defer {
    try? source.close()
    try? target.close()
  }
  while true {
    let from = try source.read(upToCount: 1 << 16) ?? Data()
    let to = try target.read(upToCount: 1 << 16) ?? Data()
    guard from == to else { throw MoveError.verificationFailed }
    if from.isEmpty { return }
  }
}

/// Moves each item of `staging` into `to`. This is a rename on the same volume.
private func publish(from staging: URL, to: URL) throws {
  let items = try FileManager.default.contentsOfDirectory(at: staging, includingPropertiesForKeys: [])
  for item in items {
    try FileManager.default.moveItem(at: item, to: to.appending(path: item.lastPathComponent))
  }
}

/// Removes the files of the old folder. The database file goes last.
///
/// The order keeps the catalog usable if one delete fails: the main database stays
/// present until everything else is gone, also the WAL sidecars. The WAL can hold
/// commits that are not in the database file. It must not go before the database.
private func removeContents(of old: URL) throws {
  let files = FileManager.default
  let names = Set(try files.contentsOfDirectory(atPath: old.path))
  // Everything else first: a preview that a delete misses, a scan remakes.
  for name in names.sorted() where !namesDatabase.contains(name) {
    try files.removeItem(at: old.appending(path: name))
  }
  // From the sidecars to the database file: the WAL does not outlive the database.
  for name in ["catalog.sqlite-shm", "catalog.sqlite-wal", databaseName] where names.contains(name) {
    try files.removeItem(at: old.appending(path: name))
  }
}

/// The file names that only the database uses.
private let namesDatabase: Set<String> = Set([databaseName]).union(databaseSidecars)
