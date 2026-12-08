import Foundation
import Testing

@testable import ShelfmarkCore

/// Search speed in a large catalog. Set SHELFMARK_PERF=1 to enable these tests.
@Suite(.enabled(if: ProcessInfo.processInfo.environment["SHELFMARK_PERF"] == "1"))
struct SearchPerformanceTests {
  /// The one measured kind of query. `--filter FiveMillion` runs all of them.
  enum Measured: String, CaseIterable, Sendable {
    case rareSubstring, commonSubstring, shortText, sizeFilter, shortTextByName
  }

  /// Five million files. The catalog builds once, when the first test starts.
  private static let fixture = try! Fixture()

  @Test(arguments: Measured.allCases)
  func searchesFiveMillionEntriesUnderOneSecond(_ measured: Measured) throws {
    let catalog = Self.fixture.catalog
    let query: SearchQuery
    switch measured {
    case .rareSubstring: query = SearchQuery(text: "zqxa")
    case .commonSubstring: query = SearchQuery(text: "ile-")
    case .shortText: query = SearchQuery(text: "fi")
    case .sizeFilter:
      query = SearchQuery(minSize: 900, sort: .sizeDescending)
    case .shortTextByName:
      // The default sort of the search screen. A two-letter needle has no FTS match.
      query = SearchQuery(text: "fi", sort: .name)
    }

    let start = ContinuousClock.Instant.now
    let hits = try catalog.search(query, limit: 100, offset: 0)
    let duration = start.duration(to: .now)

    print("\(measured.rawValue): \(duration)")
    #expect(duration < .seconds(1), "\(measured.rawValue) took \(duration)")
    #expect(hits.count == 100)
    switch measured {
    case .rareSubstring:
      #expect(hits.allSatisfy { $0.entry.name.contains("zqxa") })
    case .commonSubstring, .shortText:
      #expect(hits.allSatisfy { $0.entry.name.contains(query.text) })
    case .shortTextByName:
      #expect(hits.allSatisfy { $0.entry.name.contains("fi") })
      // The names are in the order of the sort.
      let keys = hits.map { SQLiteCatalog.nameKey($0.entry.name) }
      #expect(zip(keys, keys.dropFirst()).allSatisfy { $0 <= $1 })
    case .sizeFilter:
      #expect(hits.allSatisfy { $0.entry.size >= 900 })
      #expect(
        zip(hits, hits.dropFirst()).allSatisfy { $0.entry.size >= $1.entry.size })
    }
  }

  // MARK: - Fixture

  private struct Fixture {
    let catalog: SQLiteCatalog
    private static let rareCount = 500
    private static let batchCount = 250_000
    private static let entryCount = 5_000_000

    init() throws {
      let folder = FileManager.default.temporaryDirectory
        .appending(path: "shelfmark-perf-\(UUID().uuidString)")
      try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
      catalog = try SQLiteCatalog(databaseURL: folder.appending(path: "catalog.sqlite"))
      let source = try catalog.addSource(SourceDraft(
        kind: .disk, name: "Perf", identity: .volume(uuid: "perf", subpath: ""),
        capacity: 0, freeSpace: 0, excludes: [], previewsEnabled: true))
      let scanID = try catalog.beginScan(sourceID: source.id)
      for first in stride(from: 0, to: Self.entryCount, by: Self.batchCount) {
        try catalog.append(
          (first..<min(first + Self.batchCount, Self.entryCount)).map(Self.entry),
          scanID: scanID)
      }
      try catalog.finishScan(scanID)
    }

    private static func entry(_ index: Int) -> NewEntry {
      let name = index < Self.rareCount ? "zqxa-file-\(index).txt" : "file-\(index).txt"
      return NewEntry(
        walked: WalkedEntry(relativePath: name, name: name, size: Int64(index % 1000)))
    }
  }
}
