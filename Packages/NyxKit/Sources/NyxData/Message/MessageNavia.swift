import NyxDomain
import NyxNavia

/// What the message repository asks of Navia: the two routed packs of `NaviaManager` and its store.
///
/// The repository takes `NaviaManager` itself; the tests hand it a fake through this protocol, as
/// Android's tests mock the class.
protocol MessageNavia: Sendable {
  /// Packs the peer message `message` from `from` to `to` for the own mediator, opening Navia
  /// first when it is closed (`NaviaManager.packRouted(_:from:to:)`).
  func packRouted(_ message: String, from: String, to: String) async throws -> RoutedFrame

  /// Packs the peer message `message` from `from` to `to` on the Navia that is open right now,
  /// never opening it (`NaviaManager.packRoutedIfOpen(_:from:to:)`).
  ///
  /// - Throws: `NaviaClosedError` when Navia is not open.
  func packRoutedIfOpen(_ message: String, from: String, to: String) async throws -> RoutedFrame

  /// Whether a message from `from` to `to` waits for an Olm session
  /// (`NaviaManager.awaitsRatchetSession(from:to:)`).
  func awaitsRatchetSession(from: String, to: String) async throws -> Bool

  /// Stores `value` under `category` and `key` (`NaviaManager.insert(category:key:value:)`).
  func insert(category: String, key: String, value: String) async throws
}

extension NaviaManager: MessageNavia {}
