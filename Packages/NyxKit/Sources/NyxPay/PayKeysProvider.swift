import Foundation
import NyxDomain

/// The keys document a batch is blinded under: the saved one while it still verifies and lists the
/// epoch, otherwise a fresh one from the mediator, which has to verify under a trusted directory
/// key, carry a version not below the saved one and not be past its `expires_at`.
actor PayKeysProvider: PayKeysSource {
  private let store: PayKeysStore
  private let verifier: PayKeysVerifier
  private let fetch: @Sendable () async throws -> String?
  private let nowMillis: @Sendable () -> Int64

  init(
    store: PayKeysStore, verifier: PayKeysVerifier = PayKeysVerifier(),
    fetch: @escaping @Sendable () async throws -> String?,
    nowMillis: @escaping @Sendable () -> Int64
  ) {
    self.store = store
    self.verifier = verifier
    self.fetch = fetch
    self.nowMillis = nowMillis
  }

  /// Whether the saved document still verifies and lists `epoch`, so a batch can be blinded now.
  func holds(epoch: String) -> Bool {
    guard let saved = try? store.saved(),
      let document = try? verifier.verify(
        json: saved.json, minVersion: saved.version, now: nowMillis() / 1000)
    else { return false }
    return document.lists(epoch: epoch)
  }

  /// A verified document that has a key for `epoch`.
  ///
  /// - Throws: `PayKeysError.unavailable` when none could be fetched or it lists no key for the
  ///   epoch yet (the next month's key is published about a week before it starts), and what the
  ///   verification throws for a document that fails it.
  func document(forEpoch epoch: String) async throws -> PayKeysDocument {
    let now = nowMillis() / 1000
    if let saved = try store.saved(),
      let document = try? verifier.verify(json: saved.json, minVersion: saved.version, now: now),
      document.lists(epoch: epoch)
    {
      return document
    }
    guard let json = try await fetch() else { throw PayKeysError.unavailable }
    let document = try verifier.verify(json: json, minVersion: try store.minVersion(), now: now)
    guard document.lists(epoch: epoch) else { throw PayKeysError.unavailable }
    try store.save(json: json, version: document.keys.version)
    return document
  }
}

/// Where an issue run gets the keys document of an epoch.
protocol PayKeysSource: Sendable {
  func document(forEpoch epoch: String) async throws -> PayKeysDocument
}

enum PayKeysError: Error, Sendable, Equatable {
  case unavailable
}
