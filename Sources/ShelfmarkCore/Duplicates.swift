import Foundation

/// One set of files that carry content with the same fingerprint.
public struct DuplicateGroup: Sendable, Identifiable {
  public let fingerprint: Data
  /// The size of each copy in bytes.
  public let size: Int64
  /// The copies. A physical file appears once. Hard links count once.
  public let copies: [SearchHit]

  /// The bytes that one copy could give back. It is the size times the copies minus one.
  public var wastedBytes: Int64 { size * Int64(copies.count - 1) }

  public var id: Data { fingerprint }

  /// Makes a group. Only the catalog makes groups.
  init(fingerprint: Data, size: Int64, copies: [SearchHit]) {
    self.fingerprint = fingerprint
    self.size = size
    self.copies = copies
  }
}

/// Gives the duplicate groups of the live scans.
public protocol DuplicateReader: Sendable {
  /// Gives one page of the groups. Groups with the most wasted bytes come first.
  ///
  /// A group has at least two copies. The size of each copy is above 0 and at
  /// least `minimumSize`. Empty files never form a group.
  func duplicateGroups(minimumSize: Int64, limit: Int, offset: Int) throws -> [DuplicateGroup]
}

/// The result of one full-hash verification of a group.
///
/// `confirmed` holds the full-hash sets with at least two copies. `unavailable`
/// holds every other copy: offline, missing, dataless, unreadable or changed,
/// and a single copy whose full hash matches no other copy.
public struct VerificationResult: Sendable {
  public let confirmed: [[SearchHit]]
  public let unavailable: [SearchHit]

  init(confirmed: [[SearchHit]], unavailable: [SearchHit]) {
    self.confirmed = confirmed
    self.unavailable = unavailable
  }
}

/// Verifies the copies of a group with a full hash of each file.
///
/// The verification reads every copy fully. This work can block for a long time.
/// The caller must run it away from the main thread. A read never changes a file.
public struct DuplicateVerifier: Sendable {
  private let hasher: any FullHasher
  /// Gives the connected root of a source. Nil means the source is offline.
  private let rootOf: @Sendable (Int64) -> URL?

  public init(hasher: any FullHasher, rootOf: @escaping @Sendable (Int64) -> URL?) {
    self.hasher = hasher
    self.rootOf = rootOf
  }

  /// Hashes every readable copy and groups the copies by their full hash.
  ///
  /// It throws only when the caller cancels the current task.
  public func verify(_ group: DuplicateGroup) throws -> VerificationResult {
    try Task.checkCancellation()
    var order: [Data] = []
    var hashes: [Data: [SearchHit]] = [:]
    for copy in group.copies {
      try Task.checkCancellation()
      guard let url = Self.hashableURL(of: copy, under: rootOf(copy.entry.sourceID)) else { continue }
      do {
        let hash = try hasher.fullHash(of: url)
        if hashes[hash] == nil { order.append(hash) }
        hashes[hash, default: []].append(copy)
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        // A file that changed under the read joins no set of equal content.
        continue
      }
    }
    let confirmed = order.compactMap { hash -> [SearchHit]? in
      let copies = hashes[hash] ?? []
      return copies.count >= 2 ? copies : nil
    }
    let confirmedIDs = Set(confirmed.flatMap { $0.map(\.id) })
    // Every copy outside a set goes to `unavailable` so that no copy is lost.
    let unavailable = group.copies.filter { !confirmedIDs.contains($0.id) }
    return VerificationResult(confirmed: confirmed, unavailable: unavailable)
  }

  /// Gives the URL that a hash of this copy can read, under `root`.
  ///
  /// Nil when the source is offline, the file is not there, the file is a
  /// folder, or the file has no stored data, such as a dataless iCloud file.
  /// A read of a dataless file downloads it. This check never downloads.
  public static func hashableURL(of copy: SearchHit, under root: URL?) -> URL? {
    guard let root else { return nil }
    let url = root.appending(path: copy.path)
    var isDirectory: ObjCBool = false
    guard FileManager.default.fileExists(atPath: url.path, isDirectory: &isDirectory),
      !isDirectory.boolValue,
      !Self.isDataless(url)
    else { return nil }
    return url
  }

  /// Tells if a file has no stored content yet, such as a dataless iCloud file.
  private static func isDataless(_ url: URL) -> Bool {
    guard FileManager.default.isUbiquitousItem(at: url) else { return false }
    // A fully downloaded file is local. A file in another state has no stored data.
    let status = try? url.resourceValues(
      forKeys: [.ubiquitousItemDownloadingStatusKey]
    ).ubiquitousItemDownloadingStatus
    return status != .current && status != .downloaded
  }
}
