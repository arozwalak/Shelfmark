import Foundation

/// The item that Quick Look shows: the real file, or the stored preview of it.
public struct QuickLookItem: Sendable {
  public let url: URL
  /// The URL holds a stored preview image, not the file itself.
  public let isStoredPreview: Bool
}

/// The URL that Quick Look shows for one entry.
///
/// A connected source shows the real file with the bytes of the given path.
/// An offline source shows the stored preview image. `nil` means: show nothing.
public func quickLookItem(
  root: URL?, path: String, _ previewKey: String?, _ store: any PreviewStore
) -> QuickLookItem? {
  if let root {
    // A URL initializer can change the bytes of names. The file path must keep them.
    let url = (root.path + "/" + path).withCString {
      URL(fileURLWithFileSystemRepresentation: $0, isDirectory: false, relativeTo: nil)
    }
    return QuickLookItem(url: url, isStoredPreview: false)
  }
  guard let previewKey else { return nil }
  return QuickLookItem(url: store.url(for: previewKey), isStoredPreview: true)
}
