import CryptoKit
import Foundation
import Synchronization
import Testing

@testable import ShelfmarkCore

struct FingerprintTests {
  /// The fingerprints of equal content in different files are equal.
  @Test func equalContentGivesEqualFingerprint() throws {
    let folder = try TempFolder()
    defer { folder.remove() }
    let content = Self.pattern(1 << 20)
    let one = try folder.write("one.bin", content)
    let two = try folder.write("sub/two.bin", content)
    let fingerprinter = SampleFingerprinter()

    let first = try fingerprinter.fingerprint(of: one, size: Int64(content.count))
    let second = try fingerprinter.fingerprint(of: two, size: Int64(content.count))

    #expect(first == second)
    #expect(first.count == 32)
  }

  /// The samples carry one byte of a change at the start, in the middle, or at the end.
  @Test func differenceInStartMiddleOrEndChangesIt() throws {
    let folder = try TempFolder()
    defer { folder.remove() }
    let fingerprinter = SampleFingerprinter()
    let content = Self.pattern(1 << 20)
    let base = try fingerprinter.fingerprint(of: folder.write("base.bin", content), size: 1 << 20)
    // The middle sample starts at (1048576 - 65536) / 2.
    let changedOffsets = [1, 491_520, 1_048_575]
    for offset in changedOffsets {
      var changed = content
      changed[offset] ^= 0xFF
      let url = try folder.write("changed-\(offset)", changed)
      #expect(try fingerprinter.fingerprint(of: url, size: 1 << 20) != base)
    }
  }

  /// The expected digest comes from one-shot hashing of the size and the whole content.
  @Test func smallFilesHashWholeContent() throws {
    let folder = try TempFolder()
    defer { folder.remove() }
    let fingerprinter = SampleFingerprinter()
    let sizes = [10, 196_608]
    for size in sizes {
      let content = Self.pattern(size)
      let url = try folder.write("f-\(size)", content)
      let expected = Data(SHA256.hash(data: Self.sizePrefix(size) + content))
      #expect(try fingerprinter.fingerprint(of: url, size: Int64(size)) == expected)
    }
  }

  @Test func emptyAndUnreadableFilesGetNone() throws {
    let folder = try TempFolder()
    defer { folder.remove() }
    let empty = try folder.write("empty", Data())
    // No file is at this URL. The fingerprint of an unreadable file fails.
    let missing = folder.url.appending(path: "missing.bin")
    #expect(throws: (any Error).self) {
      try SampleFingerprinter().fingerprint(of: missing, size: 100)
    }
    let enricher = FingerprintEnricher(SampleFingerprinter())

    var emptyEntry = NewEntry(walked: WalkedEntry(relativePath: "empty", name: "empty", size: 0))
    enricher.enrich(&emptyEntry, at: empty, previous: nil, source: Self.source)
    #expect(emptyEntry.fingerprint == nil)

    var missingEntry = NewEntry(
      walked: WalkedEntry(relativePath: "missing.bin", name: "missing.bin", size: 100))
    enricher.enrich(&missingEntry, at: missing, previous: nil, source: Self.source)
    #expect(missingEntry.fingerprint == nil)
  }

  /// The previous fingerprint stays. The fingerprinter does not read the file again.
  @Test func reusesPreviousWhenSizeAndDateMatch() throws {
    let fake = CountingFingerprinter()
    let enricher = FingerprintEnricher(fake)
    let date = Date(timeIntervalSince1970: 100.5)
    var entry = NewEntry(
      walked: WalkedEntry(relativePath: "f", name: "f", size: 10, modified: date))
    let previous = PreviousFile(size: 10, modified: date, fingerprint: Data([1, 2]), previewKey: nil)

    enricher.enrich(&entry, at: URL(fileURLWithPath: "/missing"), previous: previous, source: Self.source)

    #expect(entry.fingerprint == Data([1, 2]))
    #expect(fake.calls == 0)
  }

  @Test(arguments: [(size: Int64(11), previousModified: Date(timeIntervalSince1970: 100.5)),
                    (size: Int64(10), previousModified: Date(timeIntervalSince1970: 101.5))])
  func recomputesWhenSizeOrDateChanges(size: Int64, previousModified: Date) throws {
    let fake = CountingFingerprinter()
    let enricher = FingerprintEnricher(fake)
    let date = Date(timeIntervalSince1970: 100.5)
    var entry = NewEntry(
      walked: WalkedEntry(relativePath: "f", name: "f", size: size, modified: date))
    let previous = PreviousFile(
      size: 10, modified: previousModified, fingerprint: Data([1]), previewKey: nil)

    enricher.enrich(&entry, at: URL(fileURLWithPath: "/missing"), previous: previous, source: Self.source)

    #expect(entry.fingerprint == Data([0xAB]))
    #expect(fake.calls == 1)
  }
}

// MARK: - Helpers

extension FingerprintTests {
  /// A source for calls that do not use the source.
  static let source = Source(
    id: 1,
    draft: SourceDraft(kind: .folder, name: "Disk", identity: .volume(uuid: "U", subpath: "")))

  /// Content where each byte differs from its neighbors. `size` is 0 to 1 MiB or more.
  static func pattern(_ size: Int) -> Data {
    var data = Data(count: size)
    data.withUnsafeMutableBytes { buffer in
      // A repeating pattern can hide changes. Each byte is its offset.
      for index in 0..<size { buffer[index] = UInt8(truncatingIfNeeded: index) }
    }
    return data
  }

  /// Gives `size` as UInt64 little-endian bytes, the first part of every fingerprint.
  static func sizePrefix(_ size: Int) -> Data {
    withUnsafeBytes(of: UInt64(size).littleEndian) { Data($0) }
  }
}

/// A temporary folder that holds written files. The caller removes the folder.
private final class TempFolder: @unchecked Sendable {
  let url =
    FileManager.default.temporaryDirectory.appending(path: "shelfmark-\(UUID().uuidString)")

  init() throws {
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
  }

  /// Writes `content` at `relative` and makes every folder on the path.
  func write(_ relative: String, _ content: Data) throws -> URL {
    let file = url.appending(path: relative)
    try FileManager.default.createDirectory(
      at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    try content.write(to: file)
    return file
  }

  func remove() {
    try? FileManager.default.removeItem(at: url)
  }
}

/// Counts the calls and gives the same data for every file.
private final class CountingFingerprinter: Fingerprinter {
  private let count = Mutex(0)

  /// The fingerprinter never reads. Thus the URL can be a path that does not exist.
  var calls: Int { count.withLock { $0 } }

  func fingerprint(of url: URL, size: Int64) throws -> Data {
    count.withLock { $0 += 1 }
    return Data([0xAB])
  }
}
