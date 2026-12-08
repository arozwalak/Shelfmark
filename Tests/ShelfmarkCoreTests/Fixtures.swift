import Foundation

/// Makes a new temporary folder that contains the given paths.
///
/// A key that ends with `/` is a folder. For all other keys, the value is the file size in bytes.
/// The caller removes the returned folder.
func makeTree(_ paths: [String: Int]) throws -> URL {
  let files = FileManager.default
  let root = files.temporaryDirectory.appending(path: "shelfmark-\(UUID().uuidString)")
  try files.createDirectory(at: root, withIntermediateDirectories: true)
  for (path, size) in paths {
    let url = root.appending(path: path)
    if path.hasSuffix("/") {
      try files.createDirectory(at: url, withIntermediateDirectories: true)
    } else {
      try files.createDirectory(
        at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
      try Data(count: size).write(to: url)
    }
  }
  return root
}
