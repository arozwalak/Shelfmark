import Foundation
import GRDB

extension SQLiteCatalog: DuplicateReader {
  /// Gives one page of the duplicate groups of the live scans.
  ///
  /// The index `(size, fingerprint)` drives the grouping. The count counts each
  /// physical file once: the key is the volume of the source identity and the file ID.
  public func duplicateGroups(minimumSize: Int64, limit: Int, offset: Int) throws
    -> [DuplicateGroup]
  {
    var groups: [DuplicateGroup] = []
    try pool.read { db in
      let pages = try Row.fetchAll(
        db,
        sql: """
          WITH ranked AS (
            SELECT entry.size AS size, entry.fingerprint AS fingerprint,
              COUNT(DISTINCT \(Self.volumeKey) || ':' ||
                COALESCE(CAST(entry.fileID AS TEXT), 'e' || entry.id)) AS copies
            FROM entry JOIN source ON entry.scanID = source.currentScanID
            WHERE NOT entry.isFolder AND entry.size > 0 AND entry.size >= ?
              AND entry.fingerprint IS NOT NULL
            GROUP BY entry.size, entry.fingerprint
          )
          SELECT size, fingerprint, copies FROM ranked
          WHERE copies > 1
          ORDER BY size * (copies - 1) DESC, size DESC, fingerprint
          LIMIT ? OFFSET ?
          """,
        arguments: [minimumSize, limit, offset])
      for page in pages {
        let size: Int64 = page["size"]
        let fingerprint: Data = page["fingerprint"]
        if let copies = try Self.copies(db, of: size, fingerprint: fingerprint) {
          groups.append(DuplicateGroup(fingerprint: fingerprint, size: size, copies: copies))
        }
      }
    }
    return groups
  }

  /// Gives the part that names the volume of a source, for the SQL dedupe key.
  ///
  /// A folder source and its disk share the volume UUID, the share address or
  /// the name and capacity of the unnamed volume. Files of one volume share it too.
  private static let volumeKey = """
    COALESCE(
      'v:' || json_extract(source.identity, '$.volume.uuid'),
      's:' || json_extract(source.identity, '$.share.address'),
      'u:' || json_extract(source.identity, '$.unnamedVolume.name') || '#' ||
        CAST(json_extract(source.identity, '$.unnamedVolume.capacity') AS TEXT),
      'o:' || source.id)
    """

  /// Gives the volume part of the key in Swift. It matches the SQL of `volumeKey`.
  private static func volumePart(_ identity: SourceIdentity) -> String {
    switch identity {
    case .volume(let uuid, _): return "v:" + uuid
    case .share(let address, _): return "s:" + address
    case .unnamedVolume(let name, let capacity, _):
      return "u:" + name + "#" + String(capacity)
    }
  }

  /// Gives the copies of one group, with the dedupe of physical files.
  ///
  /// Gives nil when the counted copies do not stay above one. The order follows
  /// the entry IDs, so the order of a group is stable between pages.
  private static func copies(
    _ db: Database, of size: Int64, fingerprint: Data
  ) throws -> [SearchHit]? {
    let rows = try Row.fetchAll(
      db,
      sql: """
        SELECT entry.*, source.id AS sourceID, source.name AS sourceName, source.identity AS identity
        FROM entry JOIN source ON entry.scanID = source.currentScanID
        WHERE NOT entry.isFolder AND entry.size = ? AND entry.fingerprint = ?
          AND entry.fingerprint IS NOT NULL
        ORDER BY entry.id
        """,
      arguments: [size, fingerprint])
    var keys: Set<String> = []
    var entries: [Entry] = []
    var names: [String] = []
    for row in rows {
      let identity = try JSONDecoder().decode(
        SourceIdentity.self, from: Data((row["identity"] as String).utf8))
      var key = volumePart(identity) + ":"
      if let fileID = row["fileID"] as Int64? {
        key += String(fileID)
      } else {
        // A file without a file ID counts per entry.
        key += "e" + String(row["id"] as Int64)
      }
      guard keys.insert(key).inserted else { continue }
      entries.append(Self.entry(row))
      names.append(row["sourceName"])
    }
    guard entries.count > 1 else { return nil }
    let paths = try Self.paths(db, of: entries)
    return zip(entries, names).map { entry, name in
      SearchHit(entry: entry, sourceName: name, path: paths[entry.id] ?? entry.name)
    }
  }
}
