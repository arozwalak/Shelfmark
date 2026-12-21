import Foundation
import GRDB

/// The catalog in an SQLite database.
public final class SQLiteCatalog: SourceRegistry, ScanWriter, CatalogBrowser {
  let pool: DatabasePool

  public init(databaseURL: URL) throws {
    pool = try DatabasePool(path: databaseURL.path)
    try Self.migrator.migrate(pool)
    // A scan that is not finished at this time can never finish.
    try pool.write { try $0.execute(sql: "DELETE FROM scan WHERE \(Self.isStaged)") }
  }

  /// The SQL condition for a row of `scan` that is not the live scan of a source.
  private static let isStaged =
    "id NOT IN (SELECT currentScanID FROM source WHERE currentScanID IS NOT NULL)"

  private static var migrator: DatabaseMigrator {
    var migrator = DatabaseMigrator()
    migrator.registerMigration("v1") { db in
      try db.create(table: "source") { t in
        t.autoIncrementedPrimaryKey("id")
        t.column("kind", .text).notNull()
        t.column("name", .text).notNull()
        t.column("identity", .text).notNull()
        t.column("capacity", .integer)
        t.column("freeSpace", .integer)
        t.column("excludes", .text).notNull()
        t.column("previewsEnabled", .boolean).notNull()
        t.column("lastScan", .double)
        t.column("currentScanID", .integer)
      }
      try db.create(table: "scan") { t in
        // The database must not use the ID of a removed scan again.
        t.autoIncrementedPrimaryKey("id")
        t.column("sourceID", .integer).notNull().references("source", onDelete: .cascade)
      }
      try db.create(table: "entry") { t in
        t.autoIncrementedPrimaryKey("id")
        t.column("scanID", .integer).notNull().references("scan", onDelete: .cascade)
        // This column has no foreign key. A cascade on it makes the removal of a scan very slow.
        t.column("parentID", .integer)
        t.column("name", .text).notNull()
        t.column("nameKey", .text).notNull()
        t.column("isFolder", .boolean).notNull()
        t.column("size", .integer).notNull()
        t.column("created", .double)
        t.column("modified", .double)
        t.column("ext", .text).notNull()
        t.column("typeGroup", .text).notNull()
        t.column("fileID", .integer)
        t.column("fingerprint", .blob)
        t.column("previewKey", .text)
      }
      try db.create(indexOn: "entry", columns: ["scanID", "parentID", "name"])
      try db.create(indexOn: "entry", columns: ["size"])
    }
    migrator.registerMigration("v2") { db in
      // v1 rows store `other` for every type. Classify them from their extension.
      let classify = DatabaseFunction("typeGroup", argumentCount: 1, pure: true) { values in
        values.first.flatMap(String.fromDatabaseValue).map { typeGroup(forExtension: $0).rawValue }
      }
      db.add(function: classify)
      try db.execute(sql: "UPDATE entry SET typeGroup = typeGroup(ext)")
      // The search needs the names of the v1 rows in the index too.
      try db.create(virtualTable: "entry_fts", using: FTS5()) { t in
        t.tokenizer = FTS5TokenizerDescriptor(components: ["trigram"])
        t.synchronize(withTable: "entry")
        t.column("nameKey")
      }
    }
    migrator.registerMigration("v3") { db in
      // The duplicate reader groups by size and fingerprint.
      try db.create(indexOn: "entry", columns: ["size", "fingerprint"])
    }
    migrator.registerMigration("v4") { db in
      // The default sort of the search screen orders by `nameKey`. The index lets the
      // catalog read the page in order instead of sorting a full scan.
      try db.create(indexOn: "entry", columns: ["nameKey"])
    }
    migrator.registerMigration("v5") { db in
      // An unreadable subfolder of a finished scan keeps the rows of the last readable scan.
      try db.create(table: "scanUnreadable") { t in
        t.column("scanID", .integer).notNull().references("scan", onDelete: .cascade)
        t.column("path", .text).notNull()
      }
    }
    migrator.registerMigration("v6") { db in
      // The scan of a source can drop the items whose name starts with a dot.
      try db.execute(sql: "ALTER TABLE source ADD COLUMN skipHidden INTEGER NOT NULL DEFAULT 0")
    }
    migrator.registerMigration("v7") { db in
      // The app stores a bookmark blob for each source. Only the app knows its form.
      try db.execute(sql: "ALTER TABLE source ADD COLUMN bookmark BLOB")
    }
    return migrator
  }

  /// Gives the form of a name that a search compares.
  static func nameKey(_ name: String) -> String {
    name.precomposedStringWithCanonicalMapping.lowercased()
  }

  // MARK: - Sources

  public func addSource(_ draft: SourceDraft) throws -> Source {
    try pool.write { db in
      try db.execute(
        sql: """
          INSERT INTO source
            (kind, name, identity, capacity, freeSpace, excludes, previewsEnabled, skipHidden,
             bookmark)
          VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)
          """,
        arguments: [
          draft.kind.rawValue, draft.name, try Self.json(draft.identity),
          draft.capacity, draft.freeSpace, try Self.json(draft.excludes), draft.previewsEnabled,
          draft.skipHidden, draft.bookmark,
        ])
      return Source(id: db.lastInsertedRowID, draft: draft)
    }
  }

  public func sources() throws -> [Source] {
    try pool.read { db in
      try Row.fetchAll(db, sql: "SELECT * FROM source ORDER BY id").map(Self.source)
    }
  }

  public func update(_ source: Source) throws {
    try pool.write { db in
      try db.execute(
        sql: """
          UPDATE source SET kind = ?, name = ?, identity = ?, capacity = ?, freeSpace = ?,
            excludes = ?, previewsEnabled = ?, skipHidden = ?, bookmark = ?
          WHERE id = ?
          """,
        arguments: [
          source.kind.rawValue, source.name, try Self.json(source.identity),
          source.capacity, source.freeSpace, try Self.json(source.excludes),
          source.previewsEnabled, source.skipHidden, source.bookmark, source.id,
        ])
    }
  }

  public func setBookmark(_ data: Data?, sourceID: Int64) throws {
    try pool.write { db in
      // A targeted write. It keeps every other column, for example `lastScan`.
      try db.execute(
        sql: "UPDATE source SET bookmark = ? WHERE id = ?", arguments: [data, sourceID])
    }
  }

  public func bookmark(ofSource sourceID: Int64) throws -> Data? {
    try pool.read { db in
      try Data.fetchOne(
        db, sql: "SELECT bookmark FROM source WHERE id = ?", arguments: [sourceID])
    }
  }

  public func removeSource(_ id: Int64) throws {
    try pool.write { db in
      // The foreign keys remove the scans and the entries of the source.
      try db.execute(sql: "DELETE FROM source WHERE id = ?", arguments: [id])
    }
  }

  private static func source(_ row: Row) throws -> Source {
    guard let kind = SourceKind(rawValue: row["kind"]) else { throw CatalogError.badData }
    let draft = SourceDraft(
      kind: kind, name: row["name"],
      identity: try value(SourceIdentity.self, json: row["identity"]),
      capacity: row["capacity"], freeSpace: row["freeSpace"],
      excludes: try value([String].self, json: row["excludes"]),
      previewsEnabled: row["previewsEnabled"], skipHidden: row["skipHidden"],
      bookmark: row["bookmark"])
    return Source(id: row["id"], draft: draft, lastScan: date(row["lastScan"]))
  }

  private static func value<T: Decodable>(_ type: T.Type, json: String) throws -> T {
    try JSONDecoder().decode(type, from: Data(json.utf8))
  }

  private static func json(_ value: some Encodable) throws -> String {
    String(decoding: try JSONEncoder().encode(value), as: UTF8.self)
  }

  // MARK: - Scans

  public func beginScan(sourceID: Int64) throws -> Int64 {
    try pool.write { db in
      try db.execute(sql: "INSERT INTO scan (sourceID) VALUES (?)", arguments: [sourceID])
      return db.lastInsertedRowID
    }
  }

  public func append(_ entries: [NewEntry], scanID: Int64) throws {
    try pool.write { db in
      _ = try Self.sourceID(db, ofStagedScan: scanID)
      let insert = try db.cachedStatement(
        sql: """
          INSERT INTO entry
            (scanID, parentID, name, nameKey, isFolder, size, created, modified,
             ext, typeGroup, fileID, fingerprint, previewKey)
          VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
          """)
      // The key is the bytes of a path. A `String` key joins names that are only equivalent.
      var folders: [Data: Int64] = [:]
      for entry in entries {
        let item = entry.walked
        var parentID: Int64?
        let parentPath = Data(item.relativePath.utf8.dropLast(item.name.utf8.count + 1))
        if !parentPath.isEmpty {
          parentID =
            try folders[parentPath]
            ?? Self.folderID(db, scanID: scanID, path: parentPath)
          folders[parentPath] = parentID
        }
        let ext = Self.nameKey((item.name as NSString).pathExtension)
        try insert.execute(arguments: [
          scanID, parentID, item.name, Self.nameKey(item.name), item.isFolder, item.size,
          item.created?.timeIntervalSince1970, item.modified?.timeIntervalSince1970,
          ext, typeGroup(forExtension: ext).rawValue,
          item.fileID.map { Int64(bitPattern: $0) }, entry.fingerprint, entry.previewKey,
        ])
        if item.isFolder {
          folders[Data(item.relativePath.utf8)] = db.lastInsertedRowID
        }
      }
    }
  }

  /// Gives the ID of the folder at `path` in a scan, or nil for the root.
  private static func folderID(_ db: Database, scanID: Int64, path: Data) throws -> Int64? {
    var id: Int64?
    for component in path.split(separator: UInt8(ascii: "/")) {
      let found = try Int64.fetchOne(
        db,
        sql: "SELECT id FROM entry WHERE scanID = ? AND parentID IS ? AND name = ? AND isFolder",
        arguments: [scanID, id, String(decoding: component, as: UTF8.self)])
      guard let found else { throw CatalogError.folderNotFound }
      id = found
    }
    return id
  }

  public func markUnreadable(_ paths: [String], scanID: Int64) throws {
    try pool.write { db in
      for path in paths {
        try db.execute(
          sql: "INSERT INTO scanUnreadable (scanID, path) VALUES (?, ?)",
          arguments: [scanID, path])
      }
    }
  }

  public func finishScan(_ scanID: Int64) throws {
    try pool.write { db in
      let sourceID = try Self.sourceID(db, ofStagedScan: scanID)
      // The carry-over must come first, so the folder sizes sum the carried rows too.
      try Self.carryOverUnreadable(db, sourceID: sourceID, stagedScan: scanID)
      try Self.sumFolderSizes(db, scanID: scanID)
      try db.execute(
        sql: "UPDATE source SET currentScanID = ?, lastScan = ? WHERE id = ?",
        arguments: [scanID, Date().timeIntervalSince1970, sourceID])
      // A newer staged scan of this source stays.
      try db.execute(
        sql: "DELETE FROM scan WHERE sourceID = ? AND id < ?", arguments: [sourceID, scanID])
    }
  }

  /// Adds the rows of the last readable scan under each unreadable subfolder.
  ///
  /// The carried rows keep the data of their last read: the fingerprint and the preview
  /// key of an unchanged file survive a permission lapse. The scan reports the path.
  ///
  /// The carry-over copies a subtree only when both scans know the folder row: the walk
  /// of the new scan read the folder, so a full removal of the folder is a real deletion.
  private static func carryOverUnreadable(_ db: Database, sourceID: Int64, stagedScan: Int64)
    throws
  {
    let liveScan = try Int64.fetchOne(
      db, sql: "SELECT currentScanID FROM source WHERE id = ?", arguments: [sourceID])
    guard let liveScan else { return }
    let paths = try String.fetchAll(
      db, sql: "SELECT path FROM scanUnreadable WHERE scanID = ?", arguments: [stagedScan])
    for path in paths {
      guard let oldID = try? Self.folderID(db, scanID: liveScan, path: Data(path.utf8)),
        let newID = try? Self.folderID(db, scanID: stagedScan, path: Data(path.utf8))
      else { continue }
      var pending = [(old: oldID, new: newID)]
      while !pending.isEmpty {
        let (oldParent, newParent) = pending.removeFirst()
        let rows = try Row.fetchAll(
          db,
          sql: """
            SELECT id, isFolder, name, nameKey, size, created, modified,
              ext, typeGroup, fileID, fingerprint, previewKey
            FROM entry WHERE scanID = ? AND parentID = ? ORDER BY id
            """,
          arguments: [liveScan, oldParent])
        for row in rows {
          try db.execute(
            sql: """
              INSERT INTO entry
                (scanID, parentID, name, nameKey, isFolder, size, created, modified,
                 ext, typeGroup, fileID, fingerprint, previewKey)
              VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
              """,
            arguments: [
              stagedScan, newParent, row["name"], row["nameKey"], row["isFolder"],
              row["size"], row["created"], row["modified"], row["ext"], row["typeGroup"],
              row["fileID"], row["fingerprint"], row["previewKey"],
            ])
          if row["isFolder"] {
            pending.append((row["id"], db.lastInsertedRowID))
          }
        }
      }
    }
  }

  public func discardScan(_ scanID: Int64) throws {
    try pool.write { db in
      try db.execute(
        sql: "DELETE FROM scan WHERE id = ? AND \(Self.isStaged)", arguments: [scanID])
    }
  }

  public func previousChildren(sourceID: Int64, folderPath: String) throws
    -> [Data: PreviousFile]
  {
    try pool.read { db in
      let live = try Int64.fetchOne(
        db, sql: "SELECT currentScanID FROM source WHERE id = ?", arguments: [sourceID])
      guard let live else { return [:] }
      let parentID: Int64?
      do {
        parentID = try Self.folderID(db, scanID: live, path: Data(folderPath.utf8))
      } catch CatalogError.folderNotFound {
        return [:]
      }
      let rows = try Row.fetchAll(
        db,
        sql: """
          SELECT name, size, modified, fingerprint, previewKey FROM entry
          WHERE scanID = ? AND parentID IS ? AND NOT isFolder
          """,
        arguments: [live, parentID])
      var files: [Data: PreviousFile] = [:]
      for row in rows {
        files[Data((row["name"] as String).utf8)] = PreviousFile(
          size: row["size"], modified: Self.date(row["modified"]),
          fingerprint: row["fingerprint"], previewKey: row["previewKey"])
      }
      return files
    }
  }

  private static func sourceID(_ db: Database, ofStagedScan scanID: Int64) throws -> Int64 {
    let found = try Int64.fetchOne(
      db, sql: "SELECT sourceID FROM scan WHERE id = ? AND \(isStaged)", arguments: [scanID])
    guard let found else { throw CatalogError.scanNotStaged }
    return found
  }

  private static func sumFolderSizes(_ db: Database, scanID: Int64) throws {
    // A child always has a larger ID than its parent. Thus this order sums the children first.
    let folders = try Int64.fetchAll(
      db, sql: "SELECT id FROM entry WHERE scanID = ? AND isFolder ORDER BY id DESC",
      arguments: [scanID])
    let sum = try db.cachedStatement(
      sql: """
        UPDATE entry SET size =
          (SELECT COALESCE(SUM(size), 0) FROM entry WHERE scanID = ? AND parentID = ?)
        WHERE id = ?
        """)
    for id in folders {
      try sum.execute(arguments: [scanID, id, id])
    }
  }

  // MARK: - Browse

  public func children(sourceID: Int64, parentID: Int64?, order: ChildOrder) throws -> [Entry] {
    try pool.read { db in
      let order = switch order {
      case .name: "ORDER BY entry.name ASC"
      // `nameKey` breaks equal sizes, so one page never repeats.
      case .sizeDescending: "ORDER BY entry.size DESC, entry.nameKey ASC"
      }
      return try Row.fetchAll(
        db,
        sql: """
          SELECT entry.*, source.id AS sourceID
          FROM source JOIN entry ON entry.scanID = source.currentScanID
          WHERE source.id = ? AND entry.parentID IS ?
          \(order)
          """,
        arguments: [sourceID, parentID]
      ).map(Self.entry)
    }
  }

  public func previewKeys() throws -> Set<String> {
    try pool.read { db in
      Set(try String.fetchAll(
        db,
        sql: """
          SELECT DISTINCT entry.previewKey FROM entry
          JOIN source ON entry.scanID = source.currentScanID
          WHERE entry.previewKey IS NOT NULL
          """))
    }
  }

  static func entry(_ row: Row) -> Entry {
    Entry(
      id: row["id"], sourceID: row["sourceID"], parentID: row["parentID"], name: row["name"],
      isFolder: row["isFolder"], size: row["size"],
      created: date(row["created"]), modified: date(row["modified"]), ext: row["ext"],
      typeGroup: TypeGroup(rawValue: row["typeGroup"]) ?? .other,
      fileID: (row["fileID"] as Int64?).map { UInt64(bitPattern: $0) },
      fingerprint: row["fingerprint"], previewKey: row["previewKey"])
  }

  private static func date(_ seconds: Double?) -> Date? {
    seconds.map(Date.init(timeIntervalSince1970:))
  }
}

// MARK: - Export and close

extension SQLiteCatalog: CatalogExporter, CatalogCloser {
  /// Writes a snapshot of the live catalog database to `url`.
  ///
  /// The backup of SQLite reads a consistent image while other work uses the
  /// database. The file at `url` goes away if it exists already.
  public func export(to url: URL) throws {
    try? FileManager.default.removeItem(at: url)
    let destination = try DatabaseQueue(path: url.path)
    try pool.backup(to: destination, pagesPerStep: -1)
  }

  /// Ends the use of the database. The catalog does not answer after this.
  public func close() throws {
    try pool.close()
  }
}
