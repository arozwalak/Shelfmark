import Foundation
import Synchronization

/// Opens and ends security-scoped access.
///
/// The count is per URL: a second `start` of an open URL is a no-op, and `end`
/// balances one `start`. `start` gives false when the system denies the access.
///
/// A resolved source keeps its scope for the app session: the callers of the
/// source grants never call `end`. The `end` call is for the balanced users of
/// the helper, for example the pick of a reconnect whose bookmark is lost.
final class SecurityScope: Sendable {
  /// The count of the open grants, keyed by the absolute path of the URL. One
  /// grant per path: the system call is idempotent for the same URL.
  private let counts = Mutex<[String: Int]>([:])

  /// Opens the access to `url`. It gives false when the access failed, for
  /// example when the folder is on an offline volume.
  @discardableResult
  func start(_ url: URL) -> Bool {
    let key = url.standardizedFileURL.path
    return counts.withLock { open in
      if let count = open[key] {
        open[key] = count + 1
        return true
      }
      guard url.startAccessingSecurityScopedResource() else { return false }
      open[key] = 1
      return true
    }
  }

  /// Ends one access of `url` that `start` opened. A `start` that gave false
  /// needs no `end`.
  func end(_ url: URL) {
    let key = url.standardizedFileURL.path
    counts.withLock { open in
      guard let count = open[key] else { return }
      if count <= 1 {
        open[key] = nil
        // The stop runs inside the lock. The next `start` of the URL then
        // opens and counts a new grant.
        url.stopAccessingSecurityScopedResource()
      } else {
        open[key] = count - 1
      }
    }
  }
}
