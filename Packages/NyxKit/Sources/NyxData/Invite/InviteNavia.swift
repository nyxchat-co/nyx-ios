import NyxDomain
import NyxNavia

/// What the invite repository asks of `NaviaManager` itself: the `IfOpen` operations a resumed
/// accept makes on the pending-connection records and their index, and the INVITE-ACCEPT's pack.
/// None of them opens Navia.
///
/// The repository takes `NaviaManager` itself; the tests hand it a fake through this protocol, as
/// Android's tests mock the class.
protocol InviteNavia: Sendable {
  /// The value under `category` and `key` in the Navia that is open right now
  /// (`NaviaManager.getIfOpen(category:key:)`).
  ///
  /// - Throws: `NaviaClosedError` when Navia is not open; a `DidCommError` saying `not found` for
  ///   a key the store does not hold (`NaviaManager.isMissingEntry(_:)`).
  func getIfOpen(category: String, key: String) async throws -> String

  /// Stores `value` under `category` and `key` (`NaviaManager.insertIfOpen(category:key:value:)`).
  ///
  /// - Throws: `NaviaClosedError` when Navia is not open.
  func insertIfOpen(category: String, key: String, value: String) async throws

  /// Replaces the value under `category` and `key`
  /// (`NaviaManager.updateIfOpen(category:key:value:)`).
  ///
  /// - Throws: `NaviaClosedError` when Navia is not open.
  func updateIfOpen(category: String, key: String, value: String) async throws

  /// Removes the value under `category` and `key` (`NaviaManager.removeIfOpen(category:key:)`).
  ///
  /// - Throws: `NaviaClosedError` when Navia is not open.
  func removeIfOpen(category: String, key: String) async throws

  /// Packs the peer message `message` from `from` to `to` (`NaviaManager.packRoutedIfOpen(_:from:to:)`).
  ///
  /// - Throws: `NaviaClosedError` when Navia is not open.
  func packRoutedIfOpen(_ message: String, from: String, to: String) async throws -> RoutedFrame
}

extension NaviaManager: InviteNavia {}
