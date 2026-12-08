import CryptoKit
import Foundation

/// Computes the fingerprint of one file. Reading only touches the source.
public protocol Fingerprinter: Sendable {
  /// Gives the fingerprint of the file at `url`, or throws when the file cannot be read.
  ///
  /// `size` is the size of the file. A size of 0 gives the hash of the size alone.
  func fingerprint(of url: URL, size: Int64) throws -> Data
}

public protocol FullHasher: Sendable {
  /// Gives the hash of the whole content of the file at `url`, or throws when it cannot be read.
  func fullHash(of url: URL) throws -> Data
}

/// Computes a fingerprint that identifies equal content with small chance of a false match.
///
/// It hashes the size, and then the whole file or three samples of the file.
public struct SampleFingerprinter: Fingerprinter {
  /// The size of one sample. Three samples are 196,608 bytes.
  private static let sample = 65536

  public init() {}

  public func fingerprint(of url: URL, size: Int64) throws -> Data {
    try Task.checkCancellation()
    let file = try FileHandle(forReadingFrom: url)
    defer { try? file.close() }
    var hasher = SHA256()
    hasher.update(data: Self.sizePrefix(size))
    if size <= Int64(Self.sample) * 3 {
      // An equal fingerprint must see equal content. Small files are small to read whole.
      hasher.update(data: try file.read(upToCount: Int(size)) ?? Data())
    } else {
      for offset in [Int64(0), (size - Int64(Self.sample)) / 2, size - Int64(Self.sample)] {
        try Task.checkCancellation()
        try file.seek(toOffset: UInt64(offset))
        hasher.update(data: try file.read(upToCount: Self.sample) ?? Data())
      }
    }
    return Data(hasher.finalize())
  }

  /// Gives `size` as UInt64 little-endian bytes, the first part of every fingerprint.
  private static func sizePrefix(_ size: Int64) -> Data {
    withUnsafeBytes(of: UInt64(bitPattern: size).littleEndian) { Data($0) }
  }
}

/// Computes the SHA-256 hash of a whole file. It reads in blocks and stops on cancellation.
public struct SHA256FullHasher: FullHasher {
  private static let chunkSize = 1 << 20

  public init() {}

  public func fullHash(of url: URL) throws -> Data {
    let file = try FileHandle(forReadingFrom: url)
    defer { try? file.close() }
    var hasher = SHA256()
    while let chunk = try file.read(upToCount: Self.chunkSize), !chunk.isEmpty {
      try Task.checkCancellation()
      hasher.update(data: chunk)
    }
    return Data(hasher.finalize())
  }
}

/// Stores the fingerprint of a file entry, or the fingerprint of the unchanged file.
public struct FingerprintEnricher: EntryEnricher {
  private let fingerprinter: any Fingerprinter

  public init(_ fingerprinter: any Fingerprinter) {
    self.fingerprinter = fingerprinter
  }

  public func enrich(_ entry: inout NewEntry, at url: URL, previous: PreviousFile?, source: Source) {
    // The fingerprint of an empty file says nothing about the content.
    guard entry.walked.size > 0 else { entry.fingerprint = nil; return }
    if let previous,
      previous.fingerprint != nil, previous.size == entry.walked.size,
      previous.modified == entry.walked.modified
    {
      entry.fingerprint = previous.fingerprint
      return
    }
    // A file that cannot be read gets no fingerprint. The scan goes on.
    entry.fingerprint = try? fingerprinter.fingerprint(of: url, size: entry.walked.size)
  }
}
