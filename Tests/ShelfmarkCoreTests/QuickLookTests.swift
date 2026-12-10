import Foundation
import Testing

@testable import ShelfmarkCore

struct QuickLookTests {
  /// A connected source previews the real file, and the path keeps its bytes.
  @Test func connectedFilesGetTheRealFileWithItsBytes() throws {
    let root = URL(filePath: "/Volumes/Disk", directoryHint: .isDirectory)
    let name = "\u{C9} \u{17C}\u{00F3}\u{0142}.jpg"
    let store = MemoryStore()

    let item = try #require(quickLookItem(root: root, path: "sub/" + name, "k1", store))

    #expect(!item.isStoredPreview)
    #expect(Array(item.url.path.utf8) == Array((root.path + "/sub/" + name).utf8))
  }

  /// An offline source previews the stored image of the entry.
  @Test func offlineFallsBackToTheStoredPreview() throws {
    let store = MemoryStore()

    let item = try #require(quickLookItem(root: nil, path: "a/f.jpg", "k1", store))

    #expect(item.isStoredPreview)
    #expect(item.url.lastPathComponent == "k1.jpg")
  }

  /// An offline entry with no stored image has nothing to show.
  @Test func offlineWithoutAPreviewGivesNothing() throws {
    let store = MemoryStore()

    #expect(quickLookItem(root: nil, path: "a/f.jpg", nil, store) == nil)
  }

  /// A connected source does not need the stored image.
  @Test func connectedBeatsStored() throws {
    let store = MemoryStore()

    let item = try #require(quickLookItem(root: URL(filePath: "/Volumes/Disk"), path: "f.jpg", "k1", store))

    #expect(!item.isStoredPreview)
  }
}

/// A preview store that answers every key with a folder URL.
private struct MemoryStore: PreviewStore {
  let folder = URL(filePath: "/tmp/previews", directoryHint: .isDirectory)

  func contains(_ key: String) -> Bool { true }
  func save(_ data: Data, key: String) throws {}
  func url(for key: String) -> URL { folder.appending(path: "ab/\(key).jpg") }
  func totalBytes() throws -> Int64 { 0 }
  func prune(keeping keys: Set<String>) throws {}
}
