import NyxProtocol

/// Mailbox accounts of the maximum anonymity mode: a mailbox DID is recorded in the
/// `mailbox_accounts` registry when it is made (`generateMailboxDid`), before it is returned, and
/// like a whistle DID it never goes on the main socket. Unlike a whistle registry, this one is
/// carried by a backup: a restored phone keeps its mailboxes.
extension NaviaManager {
  /// The store category of the registry: the key is `whistleAccountKey(_:)` of the mailbox DID and
  /// the value `{"did": <DID>, "established": <bool>}`.
  public static let mailboxAccountsCategory = "mailbox_accounts"

  /// Generates a DID like `generateDid(uri:routingKeys:)` and records it as a mailbox account
  /// before it is handed back; when the record cannot be written the error reaches the caller and
  /// the DID is never used.
  ///
  /// - Throws: `DidCommError` when generation or the registry write fails.
  public func generateMailboxDid(uri: String, routingKeys: [String] = []) async throws -> String {
    try await withPromptCancellation {
      log.debug("Generating a mailbox DID")
      let navia = try await lazyInterface()
      let did = try await navia.generateDid(uri: uri, routingKeys: routingKeys)
      try await navia.insert(
        category: Self.mailboxAccountsCategory, name: Self.whistleAccountKey(did),
        value: Self.whistleRecord(did, established: false))
      mailboxVerdicts[did] = true
      return did
    }
  }

  /// Whether `did` is a mailbox DID, opening Navia first when it is closed. A store read that fails
  /// throws, so an unreadable registry never reads as "not a mailbox".
  ///
  /// - Throws: `DidCommError` when the registry cannot be read.
  public func isMailboxDid(_ did: String) async throws -> Bool {
    if let verdict = mailboxVerdicts[did] { return verdict }
    let value = try await lazyInterface().get(
      category: Self.mailboxAccountsCategory, name: Self.whistleAccountKey(did))
    return keep(mailboxVerdict: !value.isEmpty, for: did)
  }

  /// `isMailboxDid(_:)` on the Navia that is open right now; it never opens Navia.
  ///
  /// - Throws: `NaviaClosedError` when Navia is not open; `DidCommError` when the registry cannot
  ///   be read.
  public func isMailboxDidIfOpen(_ did: String) async throws -> Bool {
    if let verdict = mailboxVerdicts[did] { return verdict }
    let value = try await currentInterface().get(
      category: Self.mailboxAccountsCategory, name: Self.whistleAccountKey(did))
    return keep(mailboxVerdict: !value.isEmpty, for: did)
  }

  /// `isMailboxDidIfOpen(_:)` for a caller that leaves out what it cannot be sure of: nil when the
  /// registry cannot be read for `did`.
  ///
  /// - Throws: `NaviaClosedError` when Navia is not open, which holds for every DID.
  public func mailboxVerdictIfOpen(_ did: String) async throws -> Bool? {
    do {
      return try await isMailboxDidIfOpen(did)
    } catch let closed as NaviaClosedError {
      throw closed
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      return nil
    }
  }

  /// Whether the mediator has accepted the AUTH of mailbox account `did` before: it then asks for
  /// the lower proof-of-work cost. False for an unknown DID.
  ///
  /// - Throws: `NaviaClosedError` when Navia is not open; `DidCommError` when the read fails.
  public func mailboxEstablished(_ did: String) async throws -> Bool {
    let record = try await currentInterface().get(
      category: Self.mailboxAccountsCategory, name: Self.whistleAccountKey(did))
    guard !record.isEmpty, let json = try? JSONObject(parsing: record) else { return false }
    return json.optBoolean(Self.establishedField, fallback: false)
  }

  /// Records that the mediator accepted the AUTH of mailbox account `did` (`established` true), or
  /// that it asked for the full proof-of-work again (false), on the Navia that is open now.
  ///
  /// - Throws: `NaviaClosedError` when Navia is not open; `DidCommError` when the write fails.
  public func setMailboxEstablished(_ did: String, established: Bool) async throws {
    try await currentInterface().update(
      category: Self.mailboxAccountsCategory, name: Self.whistleAccountKey(did),
      value: Self.whistleRecord(did, established: established))
  }

  /// Packs `message` from the mailbox account `from` to the peer `to` like `packRouted` (sealed in
  /// the ratchet like any peer frame), for the mailbox link's socket. Opens Navia first when it is
  /// closed.
  ///
  /// - Throws: `NotAMailboxDidError` when `from` is not a mailbox DID; `ForeignMediatorError` when
  ///   the recipient's mediator is not this build's; `DidCommError` when packing fails.
  public func packMailboxRouted(_ message: String, from: String, to: String) async throws
    -> WhistlePacked
  {
    try await withPromptCancellation {
      log.debug("Packing a mailbox routed message")
      let navia = try await lazyInterface()
      try Self.requireMailbox(await isMailboxDid(from))
      let packed = try await navia.packRouted(
        try await sealed(message, from: from, to: to), from: from, to: to)
      let routed = try ownMediatorOnly(packed)
      return WhistlePacked(
        whistleDid: from, text: routed.frame, ackId: routed.ackId, destination: to)
    }
  }

  /// `packMailboxRouted(_:from:to:)` on the Navia that is open right now; it never opens Navia.
  ///
  /// - Throws: `NaviaClosedError` when Navia is not open.
  public func packMailboxRoutedIfOpen(_ message: String, from: String, to: String) async throws
    -> WhistlePacked
  {
    try await withPromptCancellation {
      log.debug("Packing a mailbox routed message on an open Navia")
      try Self.requireMailbox(await isMailboxDidIfOpen(from))
      let packed = try await currentInterface().packRouted(
        try await sealed(message, from: from, to: to), from: from, to: to)
      let routed = try ownMediatorOnly(packed)
      return WhistlePacked(
        whistleDid: from, text: routed.frame, ackId: routed.ackId, destination: to)
    }
  }

  /// Packs `message` from the mailbox account `from` to the mediator `to` like `packDirect`: the
  /// AUTH, the ACKs and the control frames of the mailbox link, stamped `createdTime` (the
  /// mediator's time, in seconds). Opens Navia first when it is closed.
  ///
  /// - Throws: `NotAMailboxDidError` when `from` is not a mailbox DID; `DidCommError` when packing
  ///   fails.
  public func packMailboxDirect(
    _ message: String, from: String, to: String, createdTime: UInt64
  ) async throws -> WhistlePacked {
    try await withPromptCancellation {
      log.debug("Packing a mailbox direct message")
      let navia = try await lazyInterface()
      try Self.requireMailbox(await isMailboxDid(from))
      let packed = try await navia.packDirect(
        Self.outgoingMessage(message, from: from, to: to, createdTime: createdTime), from: from,
        to: to)
      return WhistlePacked(whistleDid: from, text: packed, ackId: nil)
    }
  }

  /// `packMailboxDirect(_:from:to:createdTime:)` on the Navia that is open right now; it never
  /// opens Navia.
  ///
  /// - Throws: `NaviaClosedError` when Navia is not open.
  public func packMailboxDirectIfOpen(
    _ message: String, from: String, to: String, createdTime: UInt64
  ) async throws -> WhistlePacked {
    try await withPromptCancellation {
      log.debug("Packing a mailbox direct message on an open Navia")
      try Self.requireMailbox(await isMailboxDidIfOpen(from))
      let packed = try await currentInterface().packDirect(
        Self.outgoingMessage(message, from: from, to: to, createdTime: createdTime), from: from,
        to: to)
      return WhistlePacked(whistleDid: from, text: packed, ackId: nil)
    }
  }

  /// Packs `message` from the mailbox account `from` to the peer `to` as one authcrypted frame with
  /// no forward, as `packDirectIfOpen` does for a main-socket DID, which refuses a mailbox: the inner
  /// frame of a call signal, which goes in a `call-relay` on the mailbox's own link and nowhere
  /// else. It never opens Navia.
  ///
  /// - Throws: `NotAMailboxDidError` when `from` is not a mailbox DID; `NaviaClosedError` when Navia
  ///   is not open; `DidCommError` when packing fails.
  public func packMailboxPeerDirectIfOpen(_ message: String, from: String, to: String)
    async throws -> String
  {
    try await withPromptCancellation {
      log.debug("Packing a mailbox peer direct message on an open Navia")
      try Self.requireMailbox(await isMailboxDidIfOpen(from))
      return try await currentInterface().packDirect(
        Self.outgoingMessage(message, from: from, to: to), from: from, to: to)
    }
  }

  /// Packs `message` for the move of a chat: sealed in the ratchet session of `oldDid` and `to`, as
  /// the peer reads it, and packed from `oldDid`, but written on the socket of the mailbox
  /// `mailboxDid`. The mediator sees a sealed forward from the mailbox and the main account sends
  /// nothing.
  ///
  /// - Throws: `NotAMailboxDidError` when `mailboxDid` is not a mailbox DID;
  ///   `WhistleDidOnMainSocketError` when `oldDid` is a whistle account; `RatchetNoSessionError`
  ///   when the pair has no session; `ForeignMediatorError` when the recipient names another
  ///   mediator.
  public func packMailboxRotation(
    _ message: String, from oldDid: String, via mailboxDid: String, to: String
  ) async throws -> WhistlePacked {
    try await withPromptCancellation {
      log.debug("Packing a mailbox rotation")
      let navia = try await lazyInterface()
      try Self.requireMailbox(await isMailboxDid(mailboxDid))
      try refuseWhistle(await isWhistleDid(oldDid))
      let packed = try await navia.packRouted(
        try await sealed(message, from: oldDid, to: to), from: oldDid, to: to)
      let routed = try ownMediatorOnly(packed)
      return WhistlePacked(
        whistleDid: mailboxDid, text: routed.frame, ackId: routed.ackId, destination: to)
    }
  }

  /// Refuses a main-socket pack from a whistle or a mailbox account, before the ratchet seals
  /// anything.
  func refuseLinkAccount(_ did: String) async throws {
    try refuseWhistle(await isWhistleDid(did))
    try refuseMailbox(await isMailboxDid(did))
  }

  /// `refuseLinkAccount(_:)` on the Navia that is open right now.
  func refuseLinkAccountIfOpen(_ did: String) async throws {
    try refuseWhistle(await isWhistleDidIfOpen(did))
    try refuseMailbox(await isMailboxDidIfOpen(did))
  }

  private func refuseMailbox(_ mailbox: Bool) throws(MailboxDidOnMainSocketError) {
    guard mailbox else { return }
    log.error("A pack from a mailbox account was refused on the main socket")
    throw MailboxDidOnMainSocketError()
  }

  private static func requireMailbox(_ mailbox: Bool) throws(NotAMailboxDidError) {
    guard mailbox else { throw NotAMailboxDidError() }
  }

  private func keep(mailboxVerdict: Bool, for did: String) -> Bool {
    mailboxVerdicts[did] = mailboxVerdict
    return mailboxVerdict
  }
}
