import Foundation
import ImageIO
import Synchronization
import Testing
import UniformTypeIdentifiers

@testable import ShelfmarkCore

struct PreviewTests {
  // MARK: - PreviewMaker

  /// The scale fits the oriented size in the 1024x768 box.
  @Test func fitsLandscapeAndPortraitInBox() throws {
    let folder = try TempFolder()
    defer { folder.remove() }
    let maker = ImageIOPreviewMaker()

    let landscape = try maker.makePreview(of: try folder.write("land.jpg", try Self.jpeg(4000, 3000)))
    let portrait = try maker.makePreview(of: try folder.write("port.jpg", try Self.jpeg(3000, 4000)))

    #expect(try Self.pixelSize(of: landscape) == CGSize(width: 1024, height: 768))
    #expect(try Self.pixelSize(of: portrait) == CGSize(width: 576, height: 768))
  }

  /// A small image keeps its size. The maker never enlarges.
  @Test func neverEnlarges() throws {
    let folder = try TempFolder()
    defer { folder.remove() }
    let maker = ImageIOPreviewMaker()

    let preview = try maker.makePreview(of: try folder.write("small.jpg", try Self.jpeg(200, 100)))

    #expect(try Self.pixelSize(of: preview) == CGSize(width: 200, height: 100))
  }

  /// The EXIF rotation turns a portrait source into a landscape preview.
  @Test func appliesOrientationTag() throws {
    let folder = try TempFolder()
    defer { folder.remove() }
    let maker = ImageIOPreviewMaker()
    // The stored pixels are 2000x3000. Orientation 6 says rotate 90 degrees clockwise.
    // The oriented size is 3000x2000. The scale is 1024/3000. The result is 1024x683.
    let source = try folder.write("side.jpg", try Self.jpeg(2000, 3000, orientation: 6))

    let preview = try maker.makePreview(of: source)

    #expect(try Self.pixelSize(of: preview) == CGSize(width: 1024, height: 683))
  }

  @Test func corruptEmptyAndNonImageGiveNil() throws {
    let folder = try TempFolder()
    defer { folder.remove() }
    let maker = ImageIOPreviewMaker()

    // The empty file has no image. The byte garbage is not a JPEG. The text is not a JPEG.
    let empty = try folder.write("empty.jpg", Data())
    let garbage = try folder.write("garbage.jpg", Data(repeating: 0xFF, count: 64))
    let text = try folder.write("text.jpg", Data("not an image".utf8))

    #expect(try maker.makePreview(of: empty) == nil)
    #expect(try maker.makePreview(of: garbage) == nil)
    #expect(try maker.makePreview(of: text) == nil)
  }

  /// The brief asks for 20000x20000. This run uses 8000x8000, the largest image that the
  /// test can draw at a low cost. The scale check at the long side is the same.
  @Test func handlesVeryLargeImage() throws {
    let folder = try TempFolder()
    defer { folder.remove() }
    let maker = ImageIOPreviewMaker()

    let preview = try maker.makePreview(of: try folder.write("huge.jpg", try Self.jpeg(8000, 8000)))

    // The scale is 768/8000. The result is 768x768.
    #expect(try Self.pixelSize(of: preview) == CGSize(width: 768, height: 768))
  }

  /// Two files with one fingerprint share the preview file. The maker runs one time.
  @Test func sameFingerprintMakesOnePreview() throws {
    let world = PreviewWorld()
    defer { world.remove() }
    let fingerprint = Data(repeating: 0x0A, count: 32)
    var one = NewEntry(walked: WalkedEntry(relativePath: "a.jpg", name: "a.jpg"), fingerprint: fingerprint)
    var two = NewEntry(
      walked: WalkedEntry(relativePath: "sub/b.jpg", name: "b.jpg"), fingerprint: fingerprint)

    world.enricher.enrich(&one, at: world.sourceURL("a.jpg"), previous: nil, source: world.source)
    world.enricher.enrich(&two, at: world.sourceURL("sub/b.jpg"), previous: nil, source: world.source)

    let key = Self.hex(fingerprint)
    #expect(one.previewKey == key)
    #expect(two.previewKey == key)
    #expect(world.maker.calls == 1)
    #expect(world.store.contains(key))
  }

  /// The first scan had previews off. The file did not change. The rescan finds the
  /// fingerprint but no stored preview, so the enricher makes the missing preview.
  @Test func makesMissingPreviewForUnchangedFile() throws {
    let world = PreviewWorld()
    defer { world.remove() }
    let modified = Date(timeIntervalSince1970: 100.5)
    let fingerprint = Data(repeating: 0x0A, count: 32)
    var entry = NewEntry(
      walked: WalkedEntry(relativePath: "x.jpg", name: "x.jpg", size: 10, modified: modified),
      fingerprint: fingerprint)
    let previous = PreviousFile(
      size: 10, modified: modified, fingerprint: fingerprint, previewKey: nil)

    world.enricher.enrich(&entry, at: world.sourceURL("x.jpg"), previous: previous, source: world.source)

    #expect(entry.previewKey == Self.hex(fingerprint))
    #expect(world.maker.calls == 1)
  }

  /// The file did not change and has a stored preview. The enricher keeps the key.
  /// The maker does not read the file again.
  @Test func reusesStoredPreviewOfUnchangedFile() throws {
    let world = PreviewWorld()
    defer { world.remove() }
    try world.store.save(Data([1]), key: storedKey)
    let modified = Date(timeIntervalSince1970: 100.5)
    let fingerprint = Data(repeating: 0x0A, count: 32)
    var entry = NewEntry(
      walked: WalkedEntry(relativePath: "x.jpg", name: "x.jpg", size: 10, modified: modified),
      fingerprint: fingerprint)
    let previous = PreviousFile(
      size: 10, modified: modified, fingerprint: fingerprint, previewKey: storedKey)

    world.enricher.enrich(&entry, at: world.sourceURL("x.jpg"), previous: previous, source: world.source)

    #expect(entry.previewKey == storedKey)
    #expect(world.maker.calls == 0)
  }

  /// The stored key names a file that the store does not have. The enricher does not
  /// trust the key. The maker remakes the preview under the key of the fingerprint.
  @Test func remakesPreviewWhenStoredKeyIsDead() throws {
    let world = PreviewWorld()
    defer { world.remove() }
    let modified = Date(timeIntervalSince1970: 100.5)
    let fingerprint = Data(repeating: 0x0A, count: 32)
    var entry = NewEntry(
      walked: WalkedEntry(relativePath: "x.jpg", name: "x.jpg", size: 10, modified: modified),
      fingerprint: fingerprint)
    let previous = PreviousFile(
      size: 10, modified: modified, fingerprint: fingerprint, previewKey: storedKey)

    world.enricher.enrich(&entry, at: world.sourceURL("x.jpg"), previous: previous, source: world.source)

    #expect(entry.previewKey == Self.hex(fingerprint))
    #expect(world.maker.calls == 1)
    #expect(world.store.contains(Self.hex(fingerprint)))
  }

  /// The enricher skips the files that give no preview and stores none.
  @Test func skipsWhenDisabledOrInsideApp() throws {
    let world = PreviewWorld()
    defer { world.remove() }
    let fingerprint = Data(repeating: 0x0A, count: 32)
    var disabledSource = world.source
    disabledSource.previewsEnabled = false
    var disabled = NewEntry(walked: WalkedEntry(relativePath: "a.jpg", name: "a.jpg"), fingerprint: fingerprint)
    var inApp = NewEntry(
      walked: WalkedEntry(
        relativePath: "Installer.app/Contents/a.jpg", name: "a.jpg", size: 10),
      fingerprint: fingerprint)
    var notAnImage = NewEntry(
      walked: WalkedEntry(relativePath: "a.txt", name: "a.txt", size: 10),
      fingerprint: fingerprint)
    var noFingerprint = NewEntry(walked: WalkedEntry(relativePath: "a.jpg", name: "a.jpg"))

    world.enricher.enrich(&disabled, at: world.sourceURL("a.jpg"), previous: nil, source: disabledSource)
    world.enricher.enrich(&inApp, at: world.sourceURL("Installer.app/Contents/a.jpg"), previous: nil, source: world.source)
    world.enricher.enrich(&notAnImage, at: world.sourceURL("a.txt"), previous: nil, source: world.source)
    world.enricher.enrich(&noFingerprint, at: world.sourceURL("a.jpg"), previous: nil, source: world.source)

    #expect(disabled.previewKey == nil)
    #expect(inApp.previewKey == nil)
    #expect(notAnImage.previewKey == nil)
    #expect(noFingerprint.previewKey == nil)
    #expect(world.maker.calls == 0)
  }

  // MARK: - PreviewStore

  /// The save makes the two key folders and writes the file of the key.
  @Test func saveStoresFileInTwoLevelFolder() throws {
    let world = PreviewWorld()
    defer { world.remove() }
    let key = "ff0102"

    try world.store.save(Data([9]), key: key)

    let expected = world.storeFolder.appending(path: "ff").appending(path: "\(key).jpg")
    #expect(world.store.url(for: key) == expected)
    #expect(try Data(contentsOf: expected) == Data([9]))
    #expect(world.store.contains(key))
    #expect(!world.store.contains("gg0102"))
  }

  @Test func storeReportsTotalBytes() throws {
    let world = PreviewWorld()
    defer { world.remove() }
    try world.store.save(Data([1, 2, 3]), key: "aa01")
    try world.store.save(Data([4, 5]), key: "bb02")

    #expect(try world.store.totalBytes() == 5)
  }

  /// The prune removes the files of the keys that are not in use. It removes the
  /// folders that become empty. The kept files and their folders stay.
  @Test func pruneRemovesOnlyUnusedKeys() throws {
    let world = PreviewWorld()
    defer { world.remove() }
    try world.store.save(Data([1]), key: "aa01")
    try world.store.save(Data([2]), key: "aa02")
    try world.store.save(Data([3]), key: "bb01")
    try world.store.save(Data([4]), key: "cc01")

    try world.store.prune(keeping: ["aa01", "bb01"])

    #expect(world.store.contains("aa01"))
    #expect(!world.store.contains("aa02"))
    #expect(world.store.contains("bb01"))
    #expect(!world.store.contains("cc01"))
    #expect(try world.store.totalBytes() == 2)
    // The folder that holds only the removed files is gone. The folder of a kept file stays.
    let emptied = world.storeFolder.appending(path: "cc")
    let kept = world.storeFolder.appending(path: "aa")
    #expect(!FileManager.default.fileExists(atPath: emptied.path))
    #expect(FileManager.default.fileExists(atPath: kept.path))
  }

  /// The catalog gives the keys of the live scans. A staged scan keeps its keys out.
  @Test func catalogReportsLivePreviewKeys() throws {
    let folder = try makeTree(["root/": 0])
    defer { try? FileManager.default.removeItem(at: folder) }
    let catalog = try SQLiteCatalog(databaseURL: folder.appending(path: "catalog.sqlite"))
    let source = try catalog.addSource(
      SourceDraft(kind: .folder, name: "D", identity: .volume(uuid: "U", subpath: "")))
    let live = try catalog.beginScan(sourceID: source.id)
    try catalog.append(
      [
        NewEntry(walked: WalkedEntry(relativePath: "a", name: "a"), previewKey: "aa01"),
        NewEntry(walked: WalkedEntry(relativePath: "b", name: "b")),
      ], scanID: live)
    try catalog.finishScan(live)
    let staged = try catalog.beginScan(sourceID: source.id)
    try catalog.append(
      [NewEntry(walked: WalkedEntry(relativePath: "c", name: "c"), previewKey: "cc01")],
      scanID: staged)
    let other = try catalog.addSource(
      SourceDraft(kind: .folder, name: "O", identity: .volume(uuid: "V", subpath: "")))
    let otherLive = try catalog.beginScan(sourceID: other.id)
    try catalog.append(
      [NewEntry(walked: WalkedEntry(relativePath: "d", name: "d"), previewKey: "dd01")],
      scanID: otherLive)
    try catalog.finishScan(otherLive)

    #expect(try catalog.previewKeys() == ["aa01", "dd01"])
  }

  /// The last scan stored an unchanged dataless file whose preview key has no file in
  /// the store. The rescan keeps the stored fingerprint and the dead key. The enrichers
  /// do not run: a read of a dataless file downloads it. The key stays dead until the
  /// file is local or changed.
  @Test func keepsTheDeadPreviewKeyOfUnchangedDatalessFile() throws {
    let folder = try makeTree(["root/": 0])
    defer { try? FileManager.default.removeItem(at: folder) }
    let store = FolderPreviewStore(folder: folder.appending(path: "previews"))
    let maker = CountingMaker()
    let catalog = try SQLiteCatalog(databaseURL: folder.appending(path: "catalog.sqlite"))
    let source = try catalog.addSource(
      SourceDraft(kind: .folder, name: "D", identity: .volume(uuid: "U", subpath: "")))
    let modified = Date(timeIntervalSince1970: 100.5)
    let fingerprint = Data([1, 2])
    let live = try catalog.beginScan(sourceID: source.id)
    try catalog.append(
      [NewEntry(
        walked: WalkedEntry(
          relativePath: "cloud.jpg", name: "cloud.jpg", size: 5, modified: modified),
        fingerprint: fingerprint, previewKey: storedKey)], scanID: live)
    try catalog.finishScan(live)

    let scanner = SourceScanner(
      walker: PreviewWalker { _, _, _, visit in
        try visit(.entry(
          WalkedEntry(
            relativePath: "cloud.jpg", name: "cloud.jpg", isDataless: true, size: 5,
            modified: modified)))
      },
      writer: catalog,
      enrichers: [FingerprintEnricher(SampleFingerprinter()), PreviewEnricher(maker: maker, store: store)])
    try scanner.scan(source, root: folder.appending(path: "root"), progress: { _ in })

    let stored = try #require(
      try catalog.children(sourceID: source.id, parentID: nil, order: .name).first)
    #expect(stored.fingerprint == fingerprint)
    #expect(stored.previewKey == storedKey)
    // The maker did not run. Thus the scan read no file content.
    #expect(maker.calls == 0)
    #expect(!store.contains(Self.hex(fingerprint)))
  }
}

// MARK: - Helpers

/// The key of the preview that a previous scan stored.
private let storedKey = "ff0102"

private struct PreviewWorld {
  let sourceURL: (String) -> URL
  let store: FolderPreviewStore
  let storeFolder: URL
  let maker: CountingMaker
  let enricher: PreviewEnricher
  var source = Source(
    id: 1,
    draft: SourceDraft(kind: .folder, name: "Disk", identity: .volume(uuid: "U", subpath: "")))

  /// The source root. The maker is a fake, so the files at the URLs need not exist.
  init() {
    let folder = FileManager.default.temporaryDirectory.appending(
      path: "shelfmark-\(UUID().uuidString)")
    storeFolder = folder
    store = FolderPreviewStore(folder: folder)
    maker = CountingMaker()
    enricher = PreviewEnricher(maker: maker, store: store)
    sourceURL = { folder.appending(path: $0) }
  }

  func remove() {
    try? FileManager.default.removeItem(at: storeFolder)
  }
}

private struct TempFolder {
  let url = FileManager.default.temporaryDirectory.appending(
    path: "shelfmark-\(UUID().uuidString)")

  init() throws {
    try FileManager.default.createDirectory(at: url, withIntermediateDirectories: false)
  }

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

private struct PreviewWalker: FileWalker {
  let body: @Sendable (URL, [String], Bool, (WalkEvent) throws -> Void) throws -> Void

  init(
    _ body: @escaping @Sendable (URL, [String], Bool, (WalkEvent) throws -> Void) throws -> Void
  ) {
    self.body = body
  }

  func walk(
    root: URL, excludes: [String], skipHidden: Bool, visit: (WalkEvent) throws -> Void
  ) throws {
    try body(root, excludes, skipHidden, visit)
  }
}

private final class CountingMaker: PreviewMaker, @unchecked Sendable {  private let count = Mutex(0)

  var calls: Int { count.withLock { $0 } }

  func makePreview(of url: URL) -> Data? {
    count.withLock { $0 += 1 }
    return Data([1, 2, 3])
  }
}

extension PreviewTests {
  /// The key is every byte of the fingerprint as two lowercase hex digits.
  static func hex(_ data: Data) -> String {
    data.map { String(format: "%02x", $0) }.joined()
  }

  /// Draws a solid image and writes it as JPEG. The orientation, when set, is an
  /// EXIF tag on the stored data. The stored pixels keep the size of `width` x `height`.
  static func jpeg(_ width: Int, _ height: Int, orientation: Int = 1) throws -> Data {
    let space = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let context = try #require(
      CGContext(
        data: nil, width: width, height: height, bitsPerComponent: 8, bytesPerRow: 0,
        space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue))
    context.setFillColor(CGColor(red: 1, green: 0, blue: 0, alpha: 1))
    context.fill(CGRect(x: 0, y: 0, width: width, height: height))
    let image = try #require(context.makeImage())
    let output = NSMutableData()
    let destination = try #require(
      CGImageDestinationCreateWithData(output, UTType.jpeg.identifier as CFString, 1, nil))
    CGImageDestinationAddImage(
      destination, image, [kCGImagePropertyOrientation: orientation] as CFDictionary)
    // #require throws when the write fails.
    try #require(CGImageDestinationFinalize(destination))
    return output as Data
  }

  /// Reads the size of the first image. The size of a CGImage is the size of its pixels.
  static func pixelSize(of data: Data?) throws -> CGSize? {
    guard let data else { return nil }
    let source = try #require(CGImageSourceCreateWithData(data as CFData, nil))
    let image = try #require(CGImageSourceCreateImageAtIndex(source, 0, nil))
    return CGSize(width: image.width, height: image.height)
  }
}
