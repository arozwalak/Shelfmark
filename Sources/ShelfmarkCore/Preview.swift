import CoreGraphics
import Foundation
import ImageIO
import UniformTypeIdentifiers

/// Makes a preview image of one file. Reading only touches the source.
public protocol PreviewMaker: Sendable {
  /// Gives the JPEG data of the preview, or nil when the file has no readable image.
  func makePreview(of url: URL) -> Data?
}

/// Makes a preview image with ImageIO. It reads the file and writes nothing to the source.
public struct ImageIOPreviewMaker: PreviewMaker {
  /// The box that the preview fits in.
  private static let boxSize = CGSize(width: 1024, height: 768)
  /// The JPEG quality of every saved preview.
  private static let quality = 0.7

  public init() {}

  public func makePreview(of url: URL) -> Data? {
    let options = [kCGImageSourceShouldCache: false] as CFDictionary
    guard let source = CGImageSourceCreateWithURL(url as CFURL, options),
      let pixels = Self.orientedSize(of: source)
    else { return nil }
    // The scale fits the oriented size in the box. A small image keeps its size.
    let scale = min(
      1, Self.boxSize.width / Double(pixels.width),
      Self.boxSize.height / Double(pixels.height))
    // ImageIO fits the thumbnail in a square of this side length. The side is the
    // long side of the scaled image. ImageIO never enlarges a smaller image.
    let longSide = Double(max(pixels.width, pixels.height))
    let maxPixel = max(1, Int((longSide * scale).rounded(.up)))
    let thumbnailOptions = [
      kCGImageSourceCreateThumbnailFromImageAlways: true,
      kCGImageSourceCreateThumbnailWithTransform: true,
      kCGImageSourceThumbnailMaxPixelSize: maxPixel,
      kCGImageSourceShouldCacheImmediately: true,
    ] as CFDictionary
    guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions) else {
      return nil
    }
    return Self.jpeg(from: image)
  }

  /// Gives the size of the image after the EXIF rotation and mirroring.
  private static func orientedSize(of source: CGImageSource) -> (width: Int, height: Int)? {
    guard let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any],
      let width = properties[kCGImagePropertyPixelWidth] as? Int, width > 0,
      let height = properties[kCGImagePropertyPixelHeight] as? Int, height > 0
    else { return nil }
    // An orientation of 5 to 8 rotates the image by 90 or 270 degrees. The size then swaps.
    let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
    return (5...8).contains(orientation)
      ? (width: height, height: width) : (width: width, height: height)
  }

  /// Encodes the image as JPEG with the quality of the app.
  private static func jpeg(from image: CGImage) -> Data? {
    let output = NSMutableData()
    guard let destination = CGImageDestinationCreateWithData(
      output, UTType.jpeg.identifier as CFString, 1, nil)
    else { return nil }
    CGImageDestinationAddImage(
      destination, image,
      [kCGImageDestinationLossyCompressionQuality: quality] as CFDictionary)
    guard CGImageDestinationFinalize(destination), output.length > 0 else { return nil }
    return output as Data
  }
}

/// Keeps the preview files.
public protocol PreviewStore: Sendable {
  /// Tells if the store has a preview under `key`.
  func contains(_ key: String) -> Bool
  /// Saves the preview data under `key`.
  func save(_ data: Data, key: String) throws
  /// Gives the file URL of the preview under `key`.
  func url(for key: String) -> URL
  /// Gives the size of all preview files.
  func totalBytes() throws -> Int64
  /// Removes the preview files whose keys are not in `keys`.
  func prune(keeping keys: Set<String>) throws
}

/// Keeps the preview files in one folder. The file of a key sits two folders deep.
public struct FolderPreviewStore: PreviewStore {
  /// The suffix of every preview file name.
  private static let suffix = ".jpg"
  private let folder: URL

  /// `folder` can be absent. The store makes it when it saves.
  public init(folder: URL) {
    self.folder = folder
  }

  public func url(for key: String) -> URL {
    folder.appending(path: Self.subfolder(key)).appending(path: key + Self.suffix)
  }

  public func contains(_ key: String) -> Bool {
    FileManager.default.fileExists(atPath: url(for: key).path)
  }

  public func save(_ data: Data, key: String) throws {
    try FileManager.default.createDirectory(
      at: folder.appending(path: Self.subfolder(key)), withIntermediateDirectories: true)
    try data.write(to: url(for: key), options: .atomic)
  }

  public func totalBytes() throws -> Int64 {
    guard let enumerator = FileManager.default.enumerator(
      at: folder, includingPropertiesForKeys: [.isRegularFileKey, .fileSizeKey])
    else { return 0 }
    var total: Int64 = 0
    for case let url as URL in enumerator {
      let values = try? url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
      guard values?.isRegularFile == true else { continue }
      total += Int64(values?.fileSize ?? 0)
    }
    return total
  }

  public func prune(keeping keys: Set<String>) throws {
    let files = FileManager.default
    // The folder holds the key folders. Nothing else of the app is here.
    let names = (try? files.contentsOfDirectory(atPath: folder.path)) ?? []
    for name in names {
      let subfolder = folder.appending(path: name)
      guard files.fileExists(atPath: subfolder.path) else { continue }
      let previews = (try? files.contentsOfDirectory(atPath: subfolder.path)) ?? []
      for preview in previews {
        // A file name is a key and the suffix. Every file of the store is a preview.
        guard preview.hasSuffix(Self.suffix) else { continue }
        let key = String(preview.dropLast(Self.suffix.count))
        guard !keys.contains(key) else { continue }
        try files.removeItem(at: subfolder.appending(path: preview))
      }
      // The key folder of a removed preview goes away when it holds nothing.
      if (try? files.contentsOfDirectory(atPath: subfolder.path))?.isEmpty == true {
        try files.removeItem(at: subfolder)
      }
    }
  }

  /// The key folder holds the first two characters of the key.
  private static func subfolder(_ key: String) -> String {
    String(key.prefix(2))
  }
}

/// Makes and stores a preview for the image files that a scan reads.
///
/// The scan must run `FingerprintEnricher` first. The preview key is the fingerprint.
/// The enricher remakes a preview when the store lost its file. It runs for local
/// files only. A dataless file keeps its stored preview key until the file is local
/// or changed.
public struct PreviewEnricher: EntryEnricher {
  private let maker: any PreviewMaker
  private let store: any PreviewStore

  public init(maker: any PreviewMaker, store: any PreviewStore) {
    self.maker = maker
    self.store = store
  }

  public func enrich(_ entry: inout NewEntry, at url: URL, previous: PreviousFile?, source: Source) {
    let item = entry.walked
    guard
      source.previewsEnabled, !item.isFolder, !item.isSymlink,
      typeGroup(forExtension: (item.name as NSString).pathExtension) == .image,
      !Self.isInApp(item.relativePath), let fingerprint = entry.fingerprint
    else { return }
    let key = Self.key(fingerprint)
    // An unchanged file keeps its stored preview. The maker need not read the file.
    // The store must still hold the file. A dead key falls through and gets remade.
    if let previous, previous.fingerprint == fingerprint, let stored = previous.previewKey,
      store.contains(stored)
    {
      entry.previewKey = stored
      return
    }
    // Files with the same fingerprint share one preview file.
    if store.contains(key) {
      entry.previewKey = key
      return
    }
    // A file with no readable image gives no preview. A failed save gives no preview.
    // The scan goes on in both cases.
    guard let data = maker.makePreview(of: url),
      (try? store.save(data, key: key)) != nil, store.contains(key)
    else { return }
    entry.previewKey = key
  }

  /// The key is every byte of the fingerprint as two lowercase hex digits.
  static func key(_ fingerprint: Data) -> String {
    fingerprint.map { String(format: "%02x", $0) }.joined()
  }

  /// The path sits in an app bundle when one path component ends with `.app`.
  static func isInApp(_ path: String) -> Bool {
    path.split(separator: "/", omittingEmptySubsequences: false).contains {
      $0.lowercased().hasSuffix(".app")
    }
  }
}
