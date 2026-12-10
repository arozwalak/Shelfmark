import Foundation
import GRDB

/// The kind of entry that a search returns.
public enum EntryKind: Sendable { case any, files, folders }

/// The order of the search results.
public enum SearchSort: Sendable {
  case none, name, nameDescending, sizeAscending, sizeDescending
  case sourceAscending, sourceDescending
}

/// What a search looks for.
public struct SearchQuery: Sendable {
  public var text = ""
  /// The extensions to find. The match ignores case.
  public var extensions: Set<String> = []
  public var typeGroups: Set<TypeGroup> = []
  public var minSize, maxSize: Int64?
  public var kind: EntryKind = .any
  /// An empty set finds the entries of all sources.
  public var sourceIDs: Set<Int64> = []
  public var sort: SearchSort = .none

  public init(
    text: String = "", extensions: Set<String> = [], typeGroups: Set<TypeGroup> = [],
    minSize: Int64? = nil, maxSize: Int64? = nil, kind: EntryKind = .any,
    sourceIDs: Set<Int64> = [], sort: SearchSort = .none
  ) {
    self.text = text
    self.extensions = extensions
    self.typeGroups = typeGroups
    self.minSize = minSize
    self.maxSize = maxSize
    self.kind = kind
    self.sourceIDs = sourceIDs
    self.sort = sort
  }
}

/// One result of a search.
public struct SearchHit: Sendable, Identifiable {
  public let entry: Entry
  public let sourceName: String
  /// The path from the source root, for example `a/b/c.txt`.
  public let path: String
  public var id: Int64

  /// The app makes this too, for a selection that a search did not produce.
  public init(entry: Entry, sourceName: String, path: String) {
    self.entry = entry
    self.sourceName = sourceName
    self.path = path
    id = entry.id
  }
}

/// Finds the entries of the live scans.
public protocol CatalogSearch: Sendable {
  func search(_ query: SearchQuery, limit: Int, offset: Int) throws -> [SearchHit]
}

extension SQLiteCatalog: CatalogSearch {
  public func search(_ query: SearchQuery, limit: Int, offset: Int) throws -> [SearchHit] {
    let normalized = Self.nameKey(query.text)
    var clauses: [String] = []
    var arguments: [any DatabaseValueConvertible] = []
    // FTS gives the entries whose name has the text.
    let fullText = !normalized.isEmpty && normalized.count >= 3

    if fullText {
      // FTS uses one quoted string. The reader gives every inner quote twice.
      let pattern = "\"\(normalized.replacingOccurrences(of: "\"", with: "\"\""))\""
      clauses.append("entry_fts MATCH ?")
      arguments.append(pattern)
    } else if !normalized.isEmpty {
      // FTS needs three characters. A short needle uses a substring scan.
      clauses.append("instr(entry.nameKey, ?) > 0")
      arguments.append(normalized)
    }
    if !query.extensions.isEmpty {
      clauses.append("entry.ext IN (\(Self.placeholders(query.extensions.count)))")
      arguments.append(contentsOf: query.extensions.map { Self.nameKey($0) as any DatabaseValueConvertible })
    }
    if !query.typeGroups.isEmpty {
      clauses.append("entry.typeGroup IN (\(Self.placeholders(query.typeGroups.count)))")
      arguments.append(contentsOf: query.typeGroups.map { $0.rawValue as any DatabaseValueConvertible })
    }
    if let minSize = query.minSize {
      clauses.append("entry.size >= ?")
      arguments.append(minSize)
    }
    if let maxSize = query.maxSize {
      clauses.append("entry.size <= ?")
      arguments.append(maxSize)
    }
    switch query.kind {
    case .any: break
    case .files: clauses.append("NOT entry.isFolder")
    case .folders: clauses.append("entry.isFolder")
    }
    if !query.sourceIDs.isEmpty {
      clauses.append("source.id IN (\(Self.placeholders(query.sourceIDs.count)))")
      arguments.append(contentsOf: query.sourceIDs.map { $0 as any DatabaseValueConvertible })
    }

    let order: String
    switch query.sort {
    case .none: order = ""
    // `nameKey` and `size` are not unique. The ID breaks ties, so one page never repeats.
    case .name: order = "ORDER BY entry.nameKey ASC, entry.id ASC "
    case .nameDescending: order = "ORDER BY entry.nameKey DESC, entry.id DESC "
    case .sizeAscending: order = "ORDER BY entry.size ASC, entry.id ASC "
    case .sizeDescending: order = "ORDER BY entry.size DESC, entry.id DESC "
    // Two sources can share a name. The order inside one source stays by name.
    case .sourceAscending:
      order = "ORDER BY lower(source.name) ASC, entry.nameKey ASC, entry.id ASC "
    case .sourceDescending:
      order = "ORDER BY lower(source.name) DESC, entry.nameKey DESC, entry.id DESC "
    }
    arguments.append(limit)
    arguments.append(offset)

    let whereClause = clauses.isEmpty ? "" : "WHERE \(clauses.joined(separator: " AND ")) "
    let from: String
    if fullText {
      // The index drives the join, so a page stops after `limit` matches.
      from = """
        entry JOIN entry_fts ON entry_fts.rowid = entry.id JOIN source ON
          entry.scanID = source.currentScanID
        """
    } else {
      from = """
        entry JOIN source ON
          entry.scanID = source.currentScanID
        """
    }

    var hits: [SearchHit] = []
    try pool.read { db in
      let rows = try Row.fetchAll(
        db,
        sql: """
          SELECT entry.*, source.id AS sourceID, source.name AS sourceName
          FROM \(from)
          \(whereClause)\(order)LIMIT ? OFFSET ?
          """,
        arguments: StatementArguments(arguments))
      guard !rows.isEmpty else { return }

      let entries = rows.map(Self.entry)
      let paths = try Self.paths(db, of: entries)
      hits = rows.enumerated().map { index, row in
        let entry = entries[index]
        return SearchHit(
          entry: entry, sourceName: row["sourceName"], path: paths[entry.id] ?? entry.name)
      }
    }
    return hits
  }

  /// Gives the path of one entry from its source root, for example `a/b/c.txt`.
  ///
  /// It reads the live scan. A removed entry still gives its stored path.
  public func path(of entry: Entry) throws -> String {
    try pool.read { db in
      try Self.paths(db, of: [entry])[entry.id] ?? entry.name
    }
  }

  /// Gives the path of every entry from its source root, for example `a/b/c.txt`.
  ///
  /// The parents must be in the same scan as the entry. A parent that the
  /// catalog does not hold stops the path at the deepest known name.
  static func paths(_ db: Database, of entries: [Entry]) throws -> [Int64: String] {
    var paths: [Int64: String] = [:]
    guard !entries.isEmpty else { return paths }
    var parents: [Int64: (parentID: Int64?, name: String)] = [:]
    let chain = try Row.fetchAll(
      db,
      sql: """
        WITH RECURSIVE chain(id, parentID, name) AS (
          SELECT id, parentID, name FROM entry
          WHERE id IN (\(Self.placeholders(entries.count)))
          UNION ALL
          SELECT parent.id, parent.parentID, parent.name
          FROM entry parent JOIN chain ON parent.id = chain.parentID
        )
        SELECT id, parentID, name FROM chain
        """,
      arguments: StatementArguments(entries.map(\.id)))
    for row in chain {
      parents[row["id"]] = (row["parentID"], row["name"])
    }
    for entry in entries {
      // The path joins the names from the root, so a walk must reverse them.
      var components = [entry.name]
      var current = entry.parentID
      while let id = current, let parent = parents[id] {
        components.append(parent.name)
        current = parent.parentID
      }
      paths[entry.id] = components.reversed().joined(separator: "/")
    }
    return paths
  }

  private static func placeholders(_ count: Int) -> String {
    Array(repeating: "?", count: count).joined(separator: ", ")
  }
}
