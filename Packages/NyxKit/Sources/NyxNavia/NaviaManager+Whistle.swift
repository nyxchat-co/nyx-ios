import CryptoKit
import NyxProtocol

/// Whistle accounts: a whistle DID is recorded in the `whistle_accounts` registry when it is made
/// (`generateWhistleDid`), before it is returned. The five pack variants of the main socket refuse
/// a `from` that is in the registry with `WhistleDidOnMainSocketError`, before the ratchet seals
/// anything, and a failed registry read refuses too. A whistle frame is packed by
/// `packWhistleRouted`, `packWhistleRoutedIfOpen`, `packWhistleDirect` or `packWhistleDirectIfOpen`
/// only, which hand back a `WhistlePacked` that no main-socket send accepts.
extension NaviaManager {
  /// The store category of the registry: the key is `whistleAccountKey(_:)` of the whistle DID and
  /// the value `{"did": <DID>, "established": <bool>}`. It is never backed up.
  public static let whistleAccountsCategory = "whistle_accounts"

  private static let didField = "did"
  static let establishedField = "established"

  /// The registry key of `did`: the lowercase hex SHA-256 of its UTF-8 bytes, so the store holds no
  /// DID in the clear as a key.
  public static func whistleAccountKey(_ did: String) -> String {
    SHA256.hash(data: Array(did.utf8)).map { String(format: "%02x", $0) }.joined()
  }

  /// Generates a DID like `generateDid(uri:routingKeys:)` and records it as a whistle account
  /// before it is handed back. Only a DID made here is a whistle DID (`isWhistleDid(_:)`); when the
  /// record cannot be written the error reaches the caller and the DID is never used.
  ///
  /// - Throws: `DidCommError` when generation or the registry write fails.
  public func generateWhistleDid(uri: String, routingKeys: [String] = []) async throws -> String {
    try await withPromptCancellation {
      log.debug("Generating a whistle DID")
      let navia = try await lazyInterface()
      let did = try await navia.generateDid(uri: uri, routingKeys: routingKeys)
      try await navia.insert(
        category: Self.whistleAccountsCategory, name: Self.whistleAccountKey(did),
        value: Self.whistleRecord(did, established: false))
      whistleVerdicts[did] = true
      return did
    }
  }

  /// Whether `did` is a whistle DID, opening Navia first when it is closed. Navia answers a missing
  /// entry with an empty value, which reads as no; a store read that fails throws, so an
  /// unreadable registry never reads as "not a whistle".
  ///
  /// - Throws: `DidCommError` when the registry cannot be read.
  public func isWhistleDid(_ did: String) async throws -> Bool {
    if let verdict = whistleVerdicts[did] { return verdict }
    let value = try await lazyInterface().get(
      category: Self.whistleAccountsCategory, name: Self.whistleAccountKey(did))
    return keep(verdict: !value.isEmpty, for: did)
  }

  /// `isWhistleDid(_:)` on the Navia that is open right now; it never opens Navia.
  ///
  /// - Throws: `NaviaClosedError` when Navia is not open; `DidCommError` when the registry cannot
  ///   be read.
  public func isWhistleDidIfOpen(_ did: String) async throws -> Bool {
    if let verdict = whistleVerdicts[did] { return verdict }
    let value = try await currentInterface().get(
      category: Self.whistleAccountsCategory, name: Self.whistleAccountKey(did))
    return keep(verdict: !value.isEmpty, for: did)
  }

  /// Whether the mediator has accepted the AUTH of whistle account `did` before: it then asks for
  /// the lower proof-of-work cost. False for an unknown DID.
  ///
  /// - Throws: `NaviaClosedError` when Navia is not open; `DidCommError` when the read fails.
  public func whistleEstablished(_ did: String) async throws -> Bool {
    let record = try await currentInterface().get(
      category: Self.whistleAccountsCategory, name: Self.whistleAccountKey(did))
    guard !record.isEmpty, let json = try? JSONObject(parsing: record) else { return false }
    return json.optBoolean(Self.establishedField, fallback: false)
  }

  /// Records that the mediator accepted the AUTH of whistle account `did` (`established` true), or
  /// that it asked for the full proof-of-work again (false), on the Navia that is open now.
  ///
  /// - Throws: `NaviaClosedError` when Navia is not open; `DidCommError` when the write fails.
  public func setWhistleEstablished(_ did: String, established: Bool) async throws {
    try await currentInterface().update(
      category: Self.whistleAccountsCategory, name: Self.whistleAccountKey(did),
      value: Self.whistleRecord(did, established: established))
  }

  /// Packs `message` from the whistle account `from` to the peer `to` like `packRouted` (sealed in
  /// the ratchet like any peer frame), for the whistle link's socket: the result is a `WhistlePacked`, which the main socket cannot take.
  /// Opens Navia first when it is closed.
  ///
  /// - Throws: `NotAWhistleDidError` when `from` is not a whistle DID; `ForeignMediatorError` when
  ///   the recipient's mediator is not this build's; `DidCommError` when packing fails.
  public func packWhistleRouted(_ message: String, from: String, to: String) async throws
    -> WhistlePacked
  {
    try await withPromptCancellation {
      log.debug("Packing a whistle routed message")
      let navia = try await lazyInterface()
      try Self.requireWhistle(await isWhistleDid(from))
      let packed = try await navia.packRouted(
        try await sealed(message, from: from, to: to), from: from, to: to)
      let routed = try ownMediatorOnly(packed)
      return WhistlePacked(whistleDid: from, text: routed.frame, ackId: routed.ackId)
    }
  }

  /// `packWhistleRouted(_:from:to:)` on the Navia that is open right now; it never opens Navia.
  ///
  /// - Throws: `NaviaClosedError` when Navia is not open.
  public func packWhistleRoutedIfOpen(_ message: String, from: String, to: String) async throws
    -> WhistlePacked
  {
    try await withPromptCancellation {
      log.debug("Packing a whistle routed message on an open Navia")
      try Self.requireWhistle(await isWhistleDidIfOpen(from))
      let packed = try await currentInterface().packRouted(
        try await sealed(message, from: from, to: to), from: from, to: to)
      let routed = try ownMediatorOnly(packed)
      return WhistlePacked(whistleDid: from, text: routed.frame, ackId: routed.ackId)
    }
  }

  /// Packs `message` from the whistle account `from` to the mediator `to` like `packDirect`: the
  /// AUTH and the ACKs of the whistle link, stamped `createdTime` (the mediator's time, in seconds).
  /// Opens Navia first when it is closed.
  ///
  /// - Throws: `NotAWhistleDidError` when `from` is not a whistle DID; `DidCommError` when packing
  ///   fails.
  public func packWhistleDirect(
    _ message: String, from: String, to: String, createdTime: UInt64
  ) async throws -> WhistlePacked {
    try await withPromptCancellation {
      log.debug("Packing a whistle direct message")
      let navia = try await lazyInterface()
      try Self.requireWhistle(await isWhistleDid(from))
      let packed = try await navia.packDirect(
        Self.outgoingMessage(message, from: from, to: to, createdTime: createdTime), from: from,
        to: to)
      return WhistlePacked(whistleDid: from, text: packed, ackId: nil)
    }
  }

  /// `packWhistleDirect(_:from:to:)` on the Navia that is open right now; it never opens Navia.
  ///
  /// - Throws: `NaviaClosedError` when Navia is not open.
  public func packWhistleDirectIfOpen(
    _ message: String, from: String, to: String, createdTime: UInt64
  ) async throws -> WhistlePacked {
    try await withPromptCancellation {
      log.debug("Packing a whistle direct message on an open Navia")
      try Self.requireWhistle(await isWhistleDidIfOpen(from))
      let packed = try await currentInterface().packDirect(
        Self.outgoingMessage(message, from: from, to: to, createdTime: createdTime), from: from,
        to: to)
      return WhistlePacked(whistleDid: from, text: packed, ackId: nil)
    }
  }

  /// Refuses a pack on the main socket from a whistle DID.
  func refuseWhistle(_ whistle: Bool) throws(WhistleDidOnMainSocketError) {
    guard whistle else { return }
    log.error("A pack from a whistle account was refused on the main socket")
    throw WhistleDidOnMainSocketError()
  }

  /// Refuses a whistle pack from a DID that is not a whistle account.
  private static func requireWhistle(_ whistle: Bool) throws(NotAWhistleDidError) {
    guard whistle else { throw NotAWhistleDidError() }
  }

  private func keep(verdict: Bool, for did: String) -> Bool {
    whistleVerdicts[did] = verdict
    return verdict
  }

  static func whistleRecord(_ did: String, established: Bool) -> String {
    var json = JSONObject()
    json.put(didField, did)
    json.put(establishedField, established)
    return json.serialized() ?? "{}"
  }
}
