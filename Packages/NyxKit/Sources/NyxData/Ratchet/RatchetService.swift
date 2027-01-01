import Foundation
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxNetwork
import NyxPersistence
import NyxProtocol
import os

/// Why an `init` is sent: nyx-android's `InitReason`. The raw value is the wire string.
public enum InitReason: String, Sendable, Hashable, CaseIterable {
  /// A first bundle, for a peer that has none of ours.
  case new
  /// This device was restored and lost its accounts.
  case restored
  /// A frame of the peer's did not decrypt.
  case failed
  /// The peer's keys were rotated.
  case rekey
}

/// A session between `ourDid` and `peerDid` is ready to send on. It is a nudge, not the record of
/// what is owed: what the session still owes the peer is in the database (`OwedWork`), so a nudge
/// nobody collected costs nothing.
public struct SessionReady: Sendable, Hashable, CustomStringConvertible {
  public let ourDid: String
  public let peerDid: String
  /// The session was held since a call (`RatchetService.releaseHeld()`), and is told of only now.
  public let wasHeld: Bool
  /// The session was made from a spare the main device handed over on the link pair. On a mailbox
  /// nothing is written for it at once: that would follow the frame of the link pair.
  public let fromSpare: Bool

  public init(ourDid: String, peerDid: String, wasHeld: Bool = false, fromSpare: Bool = false) {
    self.fromSpare = fromSpare
    self.ourDid = ourDid
    self.peerDid = peerDid
    self.wasHeld = wasHeld
  }

  public var description: String { "SessionReady" }
}

/// What the session of a pair still owes the peer, as written in the transaction that made the
/// session and cleared once it is done (`RatchetService.resendDone`, `RatchetService.helloDone`).
public struct OwedWork: Sendable, Hashable, CustomStringConvertible {
  public let ourDid: String
  public let peerDid: String
  /// A first frame, so the peer that sent the `init` gets its session even when there is nothing
  /// to send it.
  public let hello: Bool
  /// Whether the messages the peer may have lost go out again.
  public let resend: Bool
  /// What the peer says it still holds up to (epoch ms), for the resend.
  public let haveUntil: Int64?

  public init(ourDid: String, peerDid: String, hello: Bool, resend: Bool, haveUntil: Int64?) {
    self.ourDid = ourDid
    self.peerDid = peerDid
    self.hello = hello
    self.resend = resend
    self.haveUntil = haveUntil
  }

  public var description: String { "OwedWork(hello=\(hello), resend=\(resend))" }
}

/// What `RatchetService.acceptInit` did with an `init`.
public enum InitOutcome: String, Sendable, Hashable, CaseIterable {
  /// The sessions were replaced and the identity key pinned.
  case accepted = "ACCEPTED"
  /// As `accepted`, for an `init {restored}` whose identity key is not the one pinned before: the
  /// peer's device is another one.
  case acceptedNewKey = "ACCEPTED_NEW_KEY"
  /// As `acceptedNewKey`, and the contact of a direct chat is back on the DID it had before its last
  /// move.
  case acceptedFormerDid = "ACCEPTED_FORMER_DID"
  /// The sender is not a peer of the receiving DID.
  case refusedUnknownPeer = "REFUSED_UNKNOWN_PEER"
  /// The `init` is older than one already taken, or older than 30 days.
  case refusedStale = "REFUSED_STALE"
  /// The last `init` taken from this peer is under ten minutes old: the same limit the sender keeps.
  case refusedRateLimited = "REFUSED_RATE_LIMITED"
  /// The bundle or the frame is not well-formed.
  case refusedMalformed = "REFUSED_MALFORMED"
  /// From a group DID no roster lists yet: kept for a while, see `recheckHeldInits(_:)`.
  case held = "HELD"
}

/// Sends the `init` frames the service asks for: `RatchetInitSender`. A port so the service is
/// built before the sender, which needs the service to build the frame.
public protocol RatchetInitSending: Sendable {
  /// Builds and sends one `init` from `ourDid` to `peerDid`; nothing when the rate limit forbids
  /// it.
  func send(ourDid: String, peerDid: String, reason: InitReason, haveUntil: Int64?) async
}

/// Sends the first frame of an accepted `init`, the `hello`: `RatchetInitSender`.
public protocol RatchetHelloSending: Sendable {
  /// - Returns: whether the mediator took the frame; false leaves it owed.
  /// - Throws: `CancellationError` when the caller is cancelled.
  func sendHello(ourDid: String, peerDid: String) async throws -> Bool
}

/// The pairwise Olm sessions of this device: tables, the send choke point and the receive step
/// (navia's `docs/protocol.md`).
///
/// Every call that moves a blob (`encrypt`, `receive`, a new account after `bundle`) is one
/// transaction: the new blob is stored before the call returns. `encrypt(ourDid:peerDid:plaintext:)`
/// therefore commits the session state before the frame is packed, let alone sent, so no key can
/// reach the wire and then be reused by a state that rolled back. `receive(_:candidate:document:)`
/// decrypts, stores the session and writes the journal row in the same transaction, so a kill
/// leaves either nothing (the redelivered frame decrypts again) or a PENDING row with the
/// plaintext (the replay at the next start runs the handlers), and a redelivery of a frame already
/// journaled is never decrypted a second time.
///
/// No other lock is taken: the database runs transactions one at a time, so a read-modify-write of
/// a blob inside one cannot interleave with another, and nothing here waits on anything while
/// holding the database.
public final class RatchetService: RatchetReceiving, Sendable {
  private let store: RatchetStore
  private let journal: InboxJournalRecorder
  private let transaction: any DatabaseTransactionRunner
  private let cryptoProvider: any RatchetCryptoProvider
  private let directory: any RatchetPeerDirectory
  private let deviceStore: DeviceStore?
  private let deviceIntake: DeviceListIntake?
  private let initSender: @Sendable () -> any RatchetInitSending
  private let clock: any NyxClock
  private let newID: @Sendable () -> String
  private let log = NyxLog(.navia)

  /// Called, off the receive path, with the pair of each frame that was opened and journaled.
  private let arrivalHandler = OSAllocatedUnfairLock<(@Sendable (String, String) async -> Void)?>(
    initialState: nil)

  public func setArrivalHandler(_ handler: @escaping @Sendable (String, String) async -> Void) {
    arrivalHandler.withLock { $0 = handler }
  }

  /// Called, off the receive path, with our DID and the root of the peer when a pre-key message
  /// of that peer used up the spare bundle this device had parked with it.
  private let spareHandler = OSAllocatedUnfairLock<(@Sendable (String, String) async -> Void)?>(
    initialState: nil)

  public func setSpareUsedHandler(_ handler: @escaping @Sendable (String, String) async -> Void) {
    spareHandler.withLock { $0 = handler }
  }

  /// The streams of `sessionReady` being read.
  private let readers = OSAllocatedUnfairLock<
    (next: Int, all: [Int: AsyncStream<SessionReady>.Continuation])
  >(initialState: (0, [:]))

  private struct HeldInit: Sendable {
    let ourDid: String
    let peerDid: String
    let createdTime: Int64
    let body: JSONObject
    let heldAt: Int64
  }

  private let heldInits = OSAllocatedUnfairLock<[HeldInit]>(initialState: [])

  /// When this process last took an `init` from each pair (our DID, peer DID); in memory, bounded
  /// by the peers we know.
  private let initTakenAt = OSAllocatedUnfairLock<[PairKey: Int64]>(initialState: [:])

  private struct PairKey: Hashable {
    let ourDid: String
    let peerDid: String
  }

  /// Why nothing is sent to a pair whose session was made in the room of a call: what is owed to a
  /// seat that is new there would leave as it appears, and tell the mediator whose seat it is.
  private enum Hold: Equatable {
    /// A call is on, or nothing has released it yet.
    case inCall
    /// The call is over and the wait of this release runs.
    case releasing(Int)
  }

  /// The held pairs, in memory only: a new process holds nothing.
  private let holds = OSAllocatedUnfairLock<(next: Int, pairs: [PairKey: Hold])>(
    initialState: (0, [:]))
  private let holdSleep: @Sendable (Duration) async -> Void

  /// The bounds of the random wait of each held pair after its call.
  static let heldWaitSeconds: ClosedRange<Int64> = 30...300

  /// A roster of a full group makes up to 99 sessions at once.
  private static let readyBuffer = 256

  public init(
    store: RatchetStore,
    journal: InboxJournalRecorder,
    transaction: any DatabaseTransactionRunner,
    cryptoProvider: any RatchetCryptoProvider,
    directory: any RatchetPeerDirectory,
    deviceStore: DeviceStore? = nil,
    deviceIntake: DeviceListIntake? = nil,
    initSender: @escaping @Sendable () -> any RatchetInitSending,
    clock: any NyxClock = SystemClock(),
    newID: @escaping @Sendable () -> String = WireLimits.newID,
    holdSleep: @escaping @Sendable (Duration) async -> Void = {
      try? await Task.sleep(for: $0)
    }
  ) {
    self.holdSleep = holdSleep
    self.deviceStore = deviceStore
    self.deviceIntake = deviceIntake
    self.store = store
    self.journal = journal
    self.transaction = transaction
    self.cryptoProvider = cryptoProvider
    self.directory = directory
    self.initSender = initSender
    self.clock = clock
    self.newID = newID
  }

  private var now: Int64 { clock.currentTimeMillis }

  /// A session became ready to send on; see `SessionReady`. Emitted after the transaction that
  /// made the session has committed, and with no replay: a reader that was not there sweeps
  /// `owedWork()` and the outbox instead. Each access registers a stream that sees the nudges sent
  /// from then on; those it has not taken yet are dropped oldest first.
  public var sessionReady: AsyncStream<SessionReady> {
    let (stream, continuation) = AsyncStream.makeStream(
      of: SessionReady.self, bufferingPolicy: .bufferingNewest(Self.readyBuffer))
    let id = readers.withLock { readers in
      defer { readers.next += 1 }
      readers.all[readers.next] = continuation
      return readers.next
    }
    continuation.onTermination = { [weak self] _ in
      _ = self?.readers.withLock { $0.all.removeValue(forKey: id) }
    }
    return stream
  }

  private func emit(_ ready: SessionReady) {
    let all = readers.withLock { Array($0.all.values) }
    for reader in all { reader.yield(ready) }
  }

  // MARK: - Send

  /// Encrypts `plaintext` for `peerDid` on the session of the pair that most recently decrypted
  /// something, else the newest, and stores the new session blob before returning the ciphertext.
  ///
  /// - Throws: `RatchetNoSessionError` when the pair has no session; `RatchetCryptoError` when the
  ///   engine refuses.
  public func encrypt(ourDid: String, peerDid: String, plaintext: Data) async throws -> Data {
    try await transaction {
      try await encryptLocked(ourDid: ourDid, peerDid: peerDid, plaintext: plaintext)
    }
  }

  /// `encrypt(ourDid:peerDid:plaintext:)` for everything but the keys of a call: a held pair has
  /// no session yet as far as this goes. Read inside the write, which a hold is made in.
  func encryptUnlessHeld(ourDid: String, peerDid: String, plaintext: Data) async throws -> Data {
    try await transaction {
      if isHeld(ourDid: ourDid, peerDid: peerDid) { throw RatchetNoSessionError() }
      return try await encryptLocked(ourDid: ourDid, peerDid: peerDid, plaintext: plaintext)
    }
  }

  private func encryptLocked(ourDid: String, peerDid: String, plaintext: Data) async throws -> Data
  {
    guard let session = try await store.sessionsOf(ourDid: ourDid, peerDid: peerDid).first else {
      throw RatchetNoSessionError()
    }
    let encrypted = try cryptoProvider.get().encrypt(
      session: session.session, plaintext: plaintext)
    try await store.updateSession(sessionId: session.sessionId, session: encrypted.session)
    return encrypted.ct
  }

  /// Whether `ciphertext` is a pre-key message, the first of a session.
  public func isPreKey(_ ciphertext: Data) -> Bool {
    (try? cryptoProvider.get().isPreKey(ciphertext)) ?? false
  }

  /// Opens `ciphertext`, which came through a carrier we do not trust (a group call's SFU), and
  /// stores the session as advanced.
  ///
  /// A pre-key message opens only for a pair whose identity key is pinned (the engine refuses one
  /// under another key), and makes the session. It never journals, never leaves a failure in the
  /// store and never asks for a reset: the carrier must not be able to reset or replace a session
  /// by sending garbage.
  ///
  /// - Parameters:
  ///   - accept: judges what a session opened, inside the write that stores it: a refused message
  ///     makes no session, spends no one-time key and moves no session on.
  ///   - held: given for a message out of a call's room. A session it makes is held
  ///     (`isHeld(ourDid:peerDid:)`), nothing is told of it, and `held` runs in the same write.
  /// - Returns: the plaintext, or nil when no session opens the message or `accept` refuses it.
  public func openLive(
    ourDid: String, peerDid: String, ciphertext: Data,
    accept: @Sendable (Data) -> Bool,
    held: (@Sendable (_ peerDid: String) async throws -> Void)?
  ) async -> Data? {
    do {
      let crypto = try cryptoProvider.get()
      let (plaintext, made, isHeld) = try await transaction {
        () async throws -> (Data?, SessionReady?, Bool) in
        let (opened, made) = try await openLiveLocked(
          crypto, ourDid: ourDid, peerDid: peerDid, ciphertext: ciphertext)
        guard let opened else { return (nil, nil, false) }
        guard accept(opened) else { throw RefusedLiveMessage() }
        guard made != nil, let held else { return (opened, made, false) }
        // Before the commit, so nothing can be sealed for the pair between the two
        hold(ourDid: ourDid, peerDid: peerDid)
        try await held(peerDid)
        return (opened, made, true)
      }
      // After the commit, as `receive` does. A held pair is told of after its call, but the spare
      // it spent is owed a new one now: the row waits behind the next frame to the peer
      if let made {
        if !isHeld { emit(made) }
        do {
          try await spareUsed(by: made, ct: ciphertext)
        } catch {
          log.warning("A spent spare was not replaced (\(errorTypeName(error)))")
        }
      }
      return plaintext
    } catch {
      return nil
    }
  }

  private struct RefusedLiveMessage: Error {}

  private func openLiveLocked(
    _ crypto: any RatchetCrypto, ourDid: String, peerDid: String, ciphertext: Data
  ) async throws -> (Data?, SessionReady?) {
    let sessions = try await store.sessionsOf(ourDid: ourDid, peerDid: peerDid)
    if crypto.isPreKey(ciphertext) {
      guard let peer = try await store.getPeer(ourDid: ourDid, peerDid: peerDid),
        peer.peerIk != nil
      else { return (nil, nil) }
      do {
        let sessionId = try crypto.preKeySessionId(ciphertext)
        if let existing = sessions.first(where: { $0.sessionId == sessionId }) {
          return (try await decryptOn(crypto, existing, ciphertext), nil)
        }
        let frame = RatchetFrame(
          ourDid: ourDid, peerDid: peerDid, to: [], ct: ciphertext, frameDigest: "",
          createdTimeSeconds: 0)
        let accepted = try await acceptPreKey(crypto, frame: frame, peer: peer)
        return (accepted.plaintext, accepted.made)
      } catch is RatchetCryptoError {
        return (nil, nil)
      }
    }
    for session in sessions {
      do {
        return (try await decryptOn(crypto, session, ciphertext), nil)
      } catch let error as RatchetCryptoError {
        if error.failure == .duplicate { return (nil, nil) }
      }
    }
    return (nil, nil)
  }

  // MARK: - Held pairs

  /// Holds the pair until after the call.
  func hold(ourDid: String, peerDid: String) {
    holds.withLock { $0.pairs[PairKey(ourDid: ourDid, peerDid: peerDid)] = .inCall }
  }

  /// The erase of this phone: the account the pairs were held for is gone, and the process lives
  /// on. A wait that still runs finds nothing to release.
  public func forgetHolds() {
    holds.withLock { $0.pairs = [:] }
  }

  /// Whether nothing is to be sealed for the pair yet: its session was made in the room of a call.
  public func isHeld(ourDid: String, peerDid: String) -> Bool {
    holds.withLock { $0.pairs[PairKey(ourDid: ourDid, peerDid: peerDid)] != nil }
  }

  /// A call starts: what is held stays held however long it lasts.
  public func keepHeld() {
    holds.withLock { holds in
      for pair in holds.pairs.keys { holds.pairs[pair] = .inCall }
    }
  }

  /// The call is over: each held pair is told of as a ready session after a random wait of its
  /// own, or with the next frame from it. Returns once all are.
  public func releaseHeld() async {
    let due = holds.withLock { holds in
      holds.pairs.filter { $0.value == .inCall }.keys.map { pair in
        holds.next += 1
        holds.pairs[pair] = .releasing(holds.next)
        return (pair: pair, token: holds.next)
      }
    }
    await withTaskGroup(of: Void.self) { group in
      for (pair, token) in due {
        group.addTask { [self] in
          await holdSleep(.seconds(Int64.random(in: Self.heldWaitSeconds)))
          release(pair, waiting: .releasing(token))
        }
      }
    }
  }

  private func release(_ pair: PairKey, waiting: Hold) {
    let released = holds.withLock { holds in
      guard holds.pairs[pair] == waiting else { return false }
      holds.pairs[pair] = nil
      return true
    }
    if released {
      emit(SessionReady(ourDid: pair.ourDid, peerDid: pair.peerDid, wasHeld: true))
    }
  }

  /// A frame of the pair came over the mediator: with no call on, it is free at once.
  private func releaseOnFrame(ourDid: String, peerDid: String) {
    let pair = PairKey(ourDid: ourDid, peerDid: peerDid)
    guard let hold = holds.withLock({ $0.pairs[pair] }), hold != .inCall else { return }
    release(pair, waiting: hold)
  }

  /// The identity key pinned for `peerDid` under `ourDid`, or nil when none is.
  public func pinnedKey(ourDid: String, peerDid: String) async throws -> Data? {
    try await store.getPeer(ourDid: ourDid, peerDid: peerDid)?.peerIk
  }

  /// Whether the pair has a session to send on.
  public func hasSession(ourDid: String, peerDid: String) async throws -> Bool {
    try await store.sessionCount(ourDid: ourDid, peerDid: peerDid) > 0
  }

  // MARK: - Bundles and sessions

  /// A fresh bundle for `ourDid`: its account is made on first use, one one-time key is generated
  /// and the account holding its private half is stored before the bundle is returned.
  public func mintBundle(ourDid: String) async throws -> PeerBundle {
    try await transaction {
      let crypto = try cryptoProvider.get()
      let existing = try await store.getAccount(ourDid)
      let bundle = try crypto.bundle(account: try existing?.account ?? crypto.newAccount())
      try await store.putAccount(
        RatchetAccountRecord(
          ourDid: ourDid, account: bundle.account, createdAt: existing?.createdAt ?? now))
      return PeerBundle(ik: bundle.ik, otk: bundle.otk, kem: bundle.kem, caps: bundle.caps)
    }
  }

  /// Starts an outbound session from `ourDid` to `peerDid` on the peer's `bundle`, from a source
  /// that shares the trust root of the DID it came with (the QR or link, a group invite, a whistle
  /// accept), and pins the bundle's identity key. A bundle already in use (the same key, with a
  /// session) is a no-op, so a redelivered accept or a retried scan starts nothing twice.
  ///
  /// - Returns: true when a session was made.
  @discardableResult
  public func startOutbound(ourDid: String, peerDid: String, bundle: PeerBundle) async throws
    -> Bool
  {
    let made = try await makeSession(ourDid: ourDid, peerDid: peerDid, bundle: bundle)
    if made { emit(SessionReady(ourDid: ourDid, peerDid: peerDid)) }
    return made
  }

  /// `startOutbound` on a spare that came in a frame of the link pair (`sync lists`).
  public func startFromSpare(ourDid: String, peerDid: String, bundle: PeerBundle) async throws {
    if try await makeSession(ourDid: ourDid, peerDid: peerDid, bundle: bundle) {
      emit(SessionReady(ourDid: ourDid, peerDid: peerDid, fromSpare: true))
    }
  }

  private func makeSession(ourDid: String, peerDid: String, bundle: PeerBundle) async throws
    -> Bool
  {
    try await transaction {
      let peer = try await store.getPeer(ourDid: ourDid, peerDid: peerDid)
      if peer?.peerIk == bundle.ik,
        try await store.sessionCount(ourDid: ourDid, peerDid: peerDid) > 0
      {
        return false
      }
      try await makeOutbound(
        ourDid: ourDid, peerDid: peerDid, bundle: bundle, replace: false, lastInitTime: nil,
        owed: nil)
      return true
    }
  }

  /// Moves the pair of `ourDid` from `oldPeerDid` to `newPeerDid`, in one transaction: the
  /// sessions and the record of the old peer go, and an outbound session to the new one is
  /// started from its `bundle`, with the first frame and a resend of what was not delivered owed
  /// to it. It is the source's half of a thread rebind (`docs/protocols/whistles.md`, "Handshake
  /// messages"): the new lineage is a fresh start, as after an accept, not a continuation of the
  /// old root key.
  ///
  /// `alongside` runs in that transaction, after the pair moved: the caller's own writes for the
  /// move, so that the pair and what names it change together. Whatever it throws undoes the move
  /// and leaves the old pair as it was, and the new session is announced (`SessionReady`) only
  /// once all of it is committed, so what the flush then serves finds the thread already on the
  /// new DID.
  ///
  /// A new peer that already holds `bundle`'s identity key with a session (the same rebind taken
  /// a second time) is kept as it is, so nothing is owed twice; the old peer goes either way.
  ///
  /// - Returns: true when a session to `newPeerDid` was made.
  @discardableResult
  public func rebindPeer(
    ourDid: String, oldPeerDid: String, newPeerDid: String, bundle: PeerBundle,
    alongside: @Sendable () async throws -> Void = {}
  ) async throws -> Bool {
    let made = try await transaction {
      let lastInitTime =
        try await store.getPeer(ourDid: ourDid, peerDid: oldPeerDid)?.lastInitTime ?? 0
      try await store.deleteSessionsOf(ourDid: ourDid, peerDid: oldPeerDid)
      try await store.deletePeer(ourDid: ourDid, peerDid: oldPeerDid)
      let peer = try await store.getPeer(ourDid: ourDid, peerDid: newPeerDid)
      var kept = false
      if peer?.peerIk == bundle.ik {
        kept = try await store.sessionCount(ourDid: ourDid, peerDid: newPeerDid) > 0
      }
      if !kept {
        try await makeOutbound(
          ourDid: ourDid, peerDid: newPeerDid, bundle: bundle, replace: true, lastInitTime: nil,
          owed: Owed(hello: true, resend: true, haveUntil: nil))
      }
      try await alongside()
      // The record of the last init goes with the old peer, and a replayed one must stay refused
      if lastInitTime > 0 {
        try await directory.movedAfterInit(formerDid: oldPeerDid, at: lastInitTime * 1_000)
      }
      return !kept
    }
    if made { emit(SessionReady(ourDid: ourDid, peerDid: newPeerDid)) }
    return made
  }

  /// What an accepted `init` leaves owed to its sender.
  private struct Owed {
    let hello: Bool
    let resend: Bool
    let haveUntil: Int64?
  }

  /// Makes the outbound session; `owed` is added to what the pair already owes, nil adds nothing.
  private func makeOutbound(
    ourDid: String, peerDid: String, bundle: PeerBundle, replace: Bool, lastInitTime: Int64?,
    owed: Owed?
  ) async throws {
    let crypto = try cryptoProvider.get()
    let account: Data
    if let existing = try await store.getAccount(ourDid) {
      account = existing.account
    } else {
      account = try crypto.newAccount()
      try await store.putAccount(
        RatchetAccountRecord(ourDid: ourDid, account: account, createdAt: now))
    }
    if replace { try await store.deleteSessionsOf(ourDid: ourDid, peerDid: peerDid) }
    let session = try crypto.startOutbound(
      account: account, peerIk: bundle.ik, peerOtk: bundle.otk, peerKem: bundle.kem,
      peerCaps: bundle.caps)
    try await store.putSession(
      RatchetSessionRecord(
        sessionId: try crypto.sessionId(session: session), ourDid: ourDid, peerDid: peerDid,
        session: session, createdAt: now, lastRxAt: 0))
    try await store.trimSessions(
      ourDid: ourDid, peerDid: peerDid, keep: AppConstants.Ratchet.maxSessionsPerPair)
    let peer = try await store.getPeer(ourDid: ourDid, peerDid: peerDid)
    // A resend already owed and a new one join: the older cut-off covers both
    let cutoffs = [
      owed.flatMap { $0.resend ? $0.haveUntil : nil },
      peer.flatMap { $0.resendOwed ? $0.resendHaveUntil : nil },
    ].compactMap { $0 }
    try await store.putPeer(
      RatchetPeerRecord(
        ourDid: ourDid, peerDid: peerDid, peerIk: bundle.ik,
        lastInitTime: lastInitTime ?? peer?.lastInitTime ?? 0, initSentAt: peer?.initSentAt ?? 0,
        resendOwed: (owed?.resend ?? false) || peer?.resendOwed == true,
        resendHaveUntil: cutoffs.min(),
        helloOwed: (owed?.hello ?? false) || peer?.helloOwed == true))
  }

  /// Drops every account, session and peer record of `ourDid`: its keys are gone, or the chat is.
  public func forgetDid(_ ourDid: String) async throws {
    try await transaction {
      try await store.deleteSessionsOfDid(ourDid)
      try await store.deletePeersOfDid(ourDid)
      try await store.deleteAccount(ourDid)
    }
    initTakenAt.withLock { taken in taken = taken.filter { $0.key.ourDid != ourDid } }
    holds.withLock { holds in holds.pairs = holds.pairs.filter { $0.key.ourDid != ourDid } }
  }

  /// Drops the sessions and record of one peer of `ourDid`, so it runs inside the transaction that
  /// removes the member: a removed or departed member is sent nothing more, and nothing is
  /// rekeyed.
  public func forgetPeer(ourDid: String, peerDid: String) async throws {
    try await transaction {
      try await store.deleteSessionsOf(ourDid: ourDid, peerDid: peerDid)
      try await store.deletePeer(ourDid: ourDid, peerDid: peerDid)
    }
    let pair = PairKey(ourDid: ourDid, peerDid: peerDid)
    _ = initTakenAt.withLock { $0.removeValue(forKey: pair) }
    _ = holds.withLock { $0.pairs.removeValue(forKey: pair) }
  }

  /// Drops every session with `deviceDid`, a device of ours that was removed, and what is held
  /// about it: it is sent nothing more.
  public func forgetDevice(_ deviceDid: String) async throws {
    try await store.deletePairsWith(peerDid: deviceDid)
    initTakenAt.withLock { taken in taken = taken.filter { $0.key.peerDid != deviceDid } }
    holds.withLock { holds in holds.pairs = holds.pairs.filter { $0.key.peerDid != deviceDid } }
  }

  // MARK: - Receive

  private enum Step {
    case done(RatchetReceiveOutcome)
    case failed(RatchetDropReason, askReset: Bool)
  }

  /// Opens `frame` and journals it, in one transaction: finds the frame in the journal, or
  /// decrypts it, stores the session (and the account, for a pre-key message that used a one-time
  /// key), pins the peer's identity key when none is pinned, and admits the journal row built from
  /// the inner message by `document`. A frame already journaled is never decrypted again.
  ///
  /// A failed decrypt leaves the session state as it was. It is classified as
  /// the protocol says: a frame no session opens asks for a reset (`init {failed}`, at most one per
  /// peer per ten minutes) unless it predates our newest session or is a duplicate, and a pre-key
  /// message under another identity key than the pinned one is refused.
  public func receive(
    _ frame: RatchetFrame, candidate: InboxRow,
    document: @Sendable (RatchetWire.Inner) -> String
  ) async throws -> RatchetReceiveOutcome {
    let (step, made) = try await transaction {
      try await receiveLocked(frame, candidate: candidate, document: document)
    }
    // After the commit: a reader of the outbox that is nudged finds the session
    if let made {
      emit(made)
      try await spareUsed(by: made, ct: frame.ct)
    }
    switch step {
    case .failed(let reason, let askReset):
      // Only a peer of ours is answered: a frame from a DID we know nothing about must not make
      // this device mint a one-time key and write to an address of the sender's choosing
      if askReset, try await isKnownPeer(ourDid: frame.ourDid, peerDid: frame.peerDid) {
        await requestReset(ourDid: frame.ourDid, peerDid: frame.peerDid, reason: .failed)
      }
      return .dropped(reason)
    case .done(let outcome):
      releaseOnFrame(ourDid: frame.ourDid, peerDid: frame.peerDid)
      if let handler = arrivalHandler.withLock({ $0 }) {
        let (ours, peer) = (frame.ourDid, frame.peerDid)
        Task { await handler(ours, peer) }
      }
      return outcome
    }
  }

  /// A session made from a pre-key message of `made.peerDid` uses a one-time key of ours, which
  /// may be the spare bundle parked with that peer's root: it is marked used and replaced behind
  /// the next frame to the peer. Only a message that names the spare's own one-time key uses it:
  /// any other pre-key message leaves the spare parked.
  private func spareUsed(by made: SessionReady, ct: Data) async throws {
    guard let deviceStore else { return }
    let root = try await DeviceDirectory(store: deviceStore).rootOf(made.peerDid)
    guard let spare = try await deviceStore.spareOut(ourDid: made.ourDid, peerDid: root),
      let otk = try? cryptoProvider.get().preKeyOneTimeKey(ct),
      spare.otk == Base64Url.encode(otk)
    else { return }
    guard try await deviceStore.consumeSpareOut(ourDid: made.ourDid, peerDid: root, now: now),
      let handler = spareHandler.withLock({ $0 })
    else { return }
    await handler(made.ourDid, root)
    Diag.event(.prekeyRefill, (.outcome, 0))
  }

  // MARK: - Devices

  /// Applies the device list `frame` carries in band and says whether the frame may be opened
  /// (`RatchetReceiving.admits(_:)`). Without the device layer every frame is admitted.
  ///
  /// A list is applied only when the frame is a pre-key message that names the one-time key of the
  /// live spare this device parked with the list's root (navia's `docs/protocol.md`, 7.6), and
  /// opens on our account: a frame that would not decrypt leaves the list unapplied, and the spare
  /// is used up only by the session the frame makes. A list that is not applied is ignored, so the
  /// frame of a DID that no stored list names is dropped, and one of a listed device opens as usual.
  public func admits(_ frame: RatchetFrame) async throws -> Bool {
    guard let deviceStore else { return true }
    let devices = DeviceDirectory(store: deviceStore)
    if let blob = frame.devices {
      guard let root = DeviceListBlob.rootDid(of: blob) else { return false }
      if let deviceIntake, try await opensWithLiveSpare(frame, root: root) {
        _ = try await deviceIntake.apply(
          blob, ourDid: frame.ourDid, vouchedBy: frame.peerDid)
      }
      // The list rules over the sender: its DID has to be a device of the root the list names
      guard try await devices.rootOf(frame.peerDid) == root else { return false }
    }
    return try await !devices.isRetired(frame.peerDid)
  }

  /// Whether `frame` is a pre-key message built from the unused spare bundle parked with `root`,
  /// and one our account can open.
  private func opensWithLiveSpare(_ frame: RatchetFrame, root: String) async throws -> Bool {
    guard let deviceStore else { return false }
    let crypto = try cryptoProvider.get()
    guard crypto.isPreKey(frame.ct), let otk = try? crypto.preKeyOneTimeKey(frame.ct),
      let spare = try await deviceStore.spareOut(ourDid: frame.ourDid, peerDid: root),
      spare.consumedAt == nil, spare.otk == Base64Url.encode(otk),
      let account = try await store.getAccount(frame.ourDid)
    else { return false }
    let pinned = try await store.getPeer(ourDid: frame.ourDid, peerDid: frame.peerDid)?.peerIk
    return (try? crypto.acceptInbound(account: account.account, pinnedPeerIk: pinned, ct: frame.ct))
      != nil
  }

  /// Whether our `ourDid` records `peerDid` as its group's admin; false for a DID that is no group
  /// DID of ours.
  public func recordsAsAdmin(ourDid: String, peerDid: String) async throws -> Bool {
    try await directory.recordsAsAdmin(ourDid: ourDid, peerDid: peerDid)
  }

  /// The linked devices `root`'s list names, oldest first.
  public func listedDevices(of root: String) async throws -> [String] {
    guard let deviceStore else { return [] }
    return try await DeviceDirectory(store: deviceStore).peerDevices(root)
  }

  /// The root `did` is a device of, or `did` itself.
  public func rootOf(_ did: String) async throws -> String {
    guard let deviceStore else { return did }
    return try await DeviceDirectory(store: deviceStore).rootOf(did)
  }

  private func receiveLocked(
    _ frame: RatchetFrame, candidate: InboxRow,
    document: @Sendable (RatchetWire.Inner) -> String
  ) async throws -> (Step, SessionReady?) {
    // A frame the journal has is never decrypted a second time: its key is spent
    if try await journal.isJournaled(frame.frameDigest) {
      return (.done(.admitted(try await journal.admit(candidate))), nil)
    }

    if frame.ct.isEmpty { return (.failed(.malformed, askReset: false), nil) }
    // `admits` was asked before this transaction, and a removal can have run since
    if try await isRetired(frame.peerDid) { return (.failed(.stale, askReset: false), nil) }

    let crypto = try cryptoProvider.get()
    let sessions = try await store.sessionsOf(ourDid: frame.ourDid, peerDid: frame.peerDid)
    let peer = try await store.getPeer(ourDid: frame.ourDid, peerDid: frame.peerDid)

    let opened: (plaintext: Data, made: SessionReady?)
    do {
      opened = try await open(crypto, frame: frame, sessions: sessions, peer: peer)
    } catch let error as RatchetCryptoError {
      return (failureOf(error.failure, frame: frame, sessions: sessions), nil)
    }
    let parsed = RatchetWire.parseInner(opened.plaintext)
    // The mark first: what the sender's return owes them depends on it
    if parsed?.adm == true {
      try await directory.namesUsAdmin(ourDid: frame.ourDid, peerDid: frame.peerDid)
    }
    try await noteReturn(ourDid: frame.ourDid, peerDid: frame.peerDid, sessions: sessions)

    guard let inner = parsed else {
      log.warning("Inner message refused: not a valid message")
      return (.failed(.malformed, askReset: false), opened.made)
    }
    var row = candidate
    row.messageId = inner.id
    row.payload = document(inner)
    return (.done(.admitted(try await journal.admit(row))), opened.made)
  }

  /// Tells `directory` when `peerDid` was silent on `sessions`, as they were before this frame, for
  /// longer than the mediator keeps a frame.
  private func noteReturn(ourDid: String, peerDid: String, sessions: [RatchetSessionRecord])
    async throws
  {
    guard let previousAt = sessions.map(\.lastRxAt).max(), previousAt > 0,
      now - previousAt >= AppConstants.Group.catchUpAbsence.wholeMilliseconds
    else { return }
    try await directory.peerIsBack(ourDid: ourDid, peerDid: peerDid, previousAt: previousAt)
  }

  /// Decrypts `frame` on the right session, stores what changed, and returns the plaintext and the
  /// session it made, if any.
  private func open(
    _ crypto: any RatchetCrypto, frame: RatchetFrame, sessions: [RatchetSessionRecord],
    peer: RatchetPeerRecord?
  ) async throws -> (plaintext: Data, made: SessionReady?) {
    let ct = frame.ct
    if crypto.isPreKey(ct) {
      let sessionId = try crypto.preKeySessionId(ct)
      if let existing = sessions.first(where: { $0.sessionId == sessionId }) {
        return (try await decryptOn(crypto, existing, ct), nil)
      }
      return try await acceptPreKey(crypto, frame: frame, peer: peer)
    }
    if sessions.isEmpty { throw RatchetCryptoError(.badMac) }
    // A normal message names no session: try each until one opens it. A session that does not own
    // the frame says BadMac or Gap; the one that owns a spent key says Duplicate, and that is
    // conclusive.
    var failure: RatchetCryptoError?
    for session in sessions {
      do {
        return (try await decryptOn(crypto, session, ct), nil)
      } catch let error as RatchetCryptoError {
        if error.failure == .duplicate { throw error }
        failure = worse(failure, error)
      }
    }
    throw failure ?? RatchetCryptoError(.badMac)
  }

  /// The failure that says more of two sessions' verdicts on one frame: a deterministic one (the
  /// frame or a pickle is bad whichever session reads it) over a plain "not this session".
  private func worse(_ old: RatchetCryptoError?, _ new: RatchetCryptoError) -> RatchetCryptoError {
    guard let old else { return new }
    func rank(_ failure: RatchetFailure) -> Int {
      switch failure {
      case .malformed, .nonContributoryKey, .badPickle, .internalFault: 2
      default: 1
      }
    }
    return rank(new.failure) > rank(old.failure) ? new : old
  }

  private func decryptOn(_ crypto: any RatchetCrypto, _ session: RatchetSessionRecord, _ ct: Data)
    async throws -> Data
  {
    let decrypted = try crypto.decrypt(session: session.session, ct: ct)
    try await store.updateSessionAfterReceive(
      sessionId: session.sessionId, session: decrypted.session, lastRxAt: now)
    return decrypted.plaintext
  }

  private func acceptPreKey(
    _ crypto: any RatchetCrypto, frame: RatchetFrame, peer: RatchetPeerRecord?
  ) async throws -> (plaintext: Data, made: SessionReady?) {
    guard let account = try await store.getAccount(frame.ourDid) else {
      throw RatchetCryptoError(.missingOneTimeKey)
    }
    let inbound = try crypto.acceptInbound(
      account: account.account, pinnedPeerIk: peer?.peerIk, ct: frame.ct)
    var updated = account
    updated.account = inbound.account
    try await store.putAccount(updated)
    try await store.putSession(
      RatchetSessionRecord(
        sessionId: try crypto.sessionId(session: inbound.session), ourDid: frame.ourDid,
        peerDid: frame.peerDid, session: inbound.session, createdAt: now, lastRxAt: now))
    try await store.trimSessions(
      ourDid: frame.ourDid, peerDid: frame.peerDid,
      keep: AppConstants.Ratchet.maxSessionsPerPair)
    // The first pre-key message under a proven envelope pins the identity key when none is
    // pinned; a pinned one was already enforced by the engine. The side that asked for the reset
    // owes the resend of what the peer may have lost once the answer arrives, and the debt is
    // written with the session.
    var known =
      peer
      ?? RatchetPeerRecord(
        ourDid: frame.ourDid, peerDid: frame.peerDid, peerIk: nil, lastInitTime: 0, initSentAt: 0)
    known.peerIk = known.peerIk ?? inbound.peerIk
    known.resendOwed = known.resendOwed || known.initSentAt > 0
    try await store.putPeer(known)
    return (inbound.plaintext, SessionReady(ourDid: frame.ourDid, peerDid: frame.peerDid))
  }

  private func failureOf(
    _ failure: RatchetFailure, frame: RatchetFrame, sessions: [RatchetSessionRecord]
  ) -> Step {
    switch failure {
    case .duplicate:
      return .failed(.duplicate, askReset: false)
    case .mismatchedIdentityKey:
      log.warning("Pre-key message refused: identity key differs from the pinned one")
      return .failed(.mismatchedIdentityKey, askReset: false)
    case .malformed, .nonContributoryKey:
      return .failed(.malformed, askReset: false)
    case .badPickle, .internalFault:
      log.error("Ratchet state does not open: \(failure.rawValue)")
      Diag.event(.ratchetReset, (.cause, 1))
      return .failed(.localFault, askReset: true)
    case .badMac, .gap, .missingOneTimeKey:
      if let newest = sessions.map(\.createdAt).max(), frame.createdTimeSeconds * 1_000 < newest {
        return .failed(.stale, askReset: false)
      }
      Diag.event(.ratchetReset, (.cause, 0))
      return .failed(.resetRequested, askReset: true)
    }
  }

  // MARK: - Init

  /// The `init` envelope to send `peerDid` from `ourDid`, or nil when the rate limit forbids it: at
  /// most one per peer per ten minutes, except `restored`. A new bundle is minted and the send time
  /// stored in one transaction.
  public func buildInit(
    ourDid: String, peerDid: String, reason: InitReason, haveUntil: Int64? = nil
  ) async throws -> String? {
    let t = now
    // A restore tells every peer once, whatever was sent before; every other reason is limited
    let limited = reason != .restored
    let bundle: PeerBundle? = try await transaction {
      // A record written for a removed device would make it a known peer again
      if try await isRetired(peerDid) { return nil }
      let peer = try await store.getPeer(ourDid: ourDid, peerDid: peerDid)
      let interval = AppConstants.Ratchet.initFailedMinInterval.wholeMilliseconds
      if limited, let peer, t - peer.initSentAt < interval { return nil }
      let minted = try await mintBundle(ourDid: ourDid)
      var updated =
        peer
        ?? RatchetPeerRecord(
          ourDid: ourDid, peerDid: peerDid, peerIk: nil, lastInitTime: 0, initSentAt: t)
      updated.initSentAt = t
      try await store.putPeer(updated)
      return minted
    }
    guard let bundle else { return nil }
    var body = bundle.encoded()
    body.put("reason", reason.rawValue)
    if let haveUntil { body.put("have_until", haveUntil) }
    // A root with linked devices tells the peer its list, so the peer starts a new generation on it
    if let list = try await deviceStore?.list(root: ourDid), list.own,
      !DeviceListBlob.devices(of: list.blob).isEmpty
    {
      body.put(RatchetWire.fieldDevices, Base64Url.encode(list.blob))
    }
    var envelope = JSONObject()
    envelope.put("id", newID())
    envelope.put("type", RatchetWire.typeInit)
    envelope.put("body", body)
    return envelope.serialized()
  }

  /// Whether the pair has no session and has not been asked for one within `minInterval`: what
  /// the restore pass sends an `init {restored}` for.
  public func needsSession(
    ourDid: String, peerDid: String,
    minInterval: Duration = AppConstants.Ratchet.initFailedMinInterval
  ) async throws -> Bool {
    if try await hasSession(ourDid: ourDid, peerDid: peerDid) { return false }
    guard let peer = try await store.getPeer(ourDid: ourDid, peerDid: peerDid) else { return true }
    return now - peer.initSentAt >= minInterval.wholeMilliseconds
  }

  /// The `init` built for `peerDid` did not leave: the pair counts as not asked, so the next
  /// connect asks again.
  public func initNotSent(ourDid: String, peerDid: String) async throws {
    try await transaction {
      guard var peer = try await store.getPeer(ourDid: ourDid, peerDid: peerDid) else { return }
      peer.initSentAt = 0
      try await store.putPeer(peer)
    }
  }

  /// Asks the peer for a new session; best effort, rate-limited by `buildInit`.
  ///
  /// The reason follows from what this device holds, not from what asked: a `failed` for a pair
  /// this device has no record of at all (no `init` sent, none taken, no session, no pinned key) is
  /// a `restored`, because the conversation tables came back from a backup and the ratchet's did
  /// not. A `restored` carries `have_until`, the time of the newest message the archive held, which
  /// tells the peer to resend everything newer than that as well; `haveUntil` defaults to the
  /// directory's, which is the same value on every connect.
  public func requestReset(
    ourDid: String, peerDid: String, reason: InitReason, haveUntil: Int64? = nil
  ) async {
    do {
      let known = try await store.getPeer(ourDid: ourDid, peerDid: peerDid) != nil
      let effective: InitReason = reason == .failed && !known ? .restored : reason
      var until = haveUntil
      if effective == .restored, until == nil { until = try await directory.haveUntil() }
      await initSender().send(
        ourDid: ourDid, peerDid: peerDid, reason: effective, haveUntil: until)
    } catch is CancellationError {
      return
    } catch {
      log.warning("A reset was not asked for (\(errorTypeName(error)))")
    }
  }

  /// What sessions still owe their peers, for the pairs that have a session: read at each connect,
  /// so a nudge (`sessionReady`) that was missed, or a process that died between the commit and the
  /// work, loses nothing.
  public func owedWork() async throws -> [OwedWork] {
    var owed: [OwedWork] = []
    for peer in try await store.peersWithOwedWork() {
      guard try await store.sessionCount(ourDid: peer.ourDid, peerDid: peer.peerDid) > 0 else {
        continue
      }
      owed.append(
        OwedWork(
          ourDid: peer.ourDid, peerDid: peer.peerDid, hello: peer.helloOwed,
          resend: peer.resendOwed, haveUntil: peer.resendHaveUntil))
    }
    return owed
  }

  /// What `ourDid`'s session with `peerDid` owes now, or nil when nothing.
  public func owedOf(ourDid: String, peerDid: String) async throws -> OwedWork? {
    guard let peer = try await store.getPeer(ourDid: ourDid, peerDid: peerDid) else { return nil }
    if !peer.helloOwed && !peer.resendOwed { return nil }
    return OwedWork(
      ourDid: ourDid, peerDid: peerDid, hello: peer.helloOwed, resend: peer.resendOwed,
      haveUntil: peer.resendHaveUntil)
  }

  /// Owes `peerDid` a resend of what `ourDid` sent it and has no delivery for: after a rebind the
  /// peer dropped what we sent from the old DID in between, and the session to the new DID carries
  /// it again.
  public func oweResend(ourDid: String, peerDid: String) async throws {
    if try await store.oweResend(ourDid: ourDid, peerDid: peerDid) > 0 {
      emit(SessionReady(ourDid: ourDid, peerDid: peerDid))
    }
  }

  /// The resend owed to `peerDid` has run.
  public func resendDone(ourDid: String, peerDid: String) async throws {
    try await store.clearResendOwed(ourDid: ourDid, peerDid: peerDid)
  }

  /// The first frame owed to `peerDid` was acknowledged by the mediator.
  public func helloDone(ourDid: String, peerDid: String) async throws {
    try await store.clearHelloOwed(ourDid: ourDid, peerDid: peerDid)
  }

  /// Applies an `init` from `peerDid` to `ourDid`: the sender has to be a peer of ours, its outer
  /// `created_time` newer than the last `init` taken from it and under 30 days old. Every older
  /// session of the pair goes, the bundle's identity key is pinned, and an outbound session is
  /// made, so our next frame is a pre-key message. An `init` from the pinned DID is taken whatever
  /// its reason; one that pins another identity key than the one before, whatever its reason,
  /// answers `acceptedNewKey`, and the chat line and the cleared verified flag are written in the
  /// same transaction as the key. Another key is a new device and is owed no resend and ignores
  /// `have_until`; an `init` on the pinned key that is `failed` or `restored` owes the resend.
  ///
  /// At most one `init` is taken from a peer in ten minutes
  /// (`AppConstants.Ratchet.initFailedMinInterval`), whatever its reason, so a peer cannot make the
  /// device replace sessions and resend history without end; an honest sender keeps the same limit,
  /// and the refused one is asked for again by its next undecryptable frame.
  ///
  /// An `init` from a group DID no roster lists yet is held (`recheckHeldInits(_:)`).
  ///
  /// One sender that is not a peer is let in: the DID the contact of a direct chat had before its
  /// last move, with reason `restored` and a `created_time` after that move. Its device came back
  /// from a backup older than the move. The pair and the chat go back to that DID in the same
  /// transaction, in which `onMovedBack` runs with the DID the contact leaves, and it counts as a
  /// new device whatever its key.
  /// It stays refused while another chat or a group member holds that DID.
  public func acceptInit(
    ourDid: String, peerDid: String, createdTimeSeconds: Int64?, body: JSONObject?,
    onMovedBack: @Sendable (_ leftDid: String) -> Void = { _ in }
  ) async throws -> InitOutcome {
    guard let createdTimeSeconds, let body else { return .refusedMalformed }
    guard let bundle = PeerBundle.decode(body),
      let reason = InitReason(rawValue: body.optString("reason"))
    else { return .refusedMalformed }
    let t = now
    if createdTimeSeconds * 1_000 < t - AppConstants.Ratchet.initMaxAge.wholeMilliseconds {
      return .refusedStale
    }

    // A `restored` is judged by the chats and groups alone: a send that held the former DID across
    // the contact's move leaves a row under it, which would pass for a peer
    let known =
      reason == .restored
      ? try await directory.isKnownPeer(ourDid: ourDid, peerDid: peerDid)
      : try await isKnownPeer(ourDid: ourDid, peerDid: peerDid)
    let moved =
      known || reason != .restored
      ? nil : try await directory.movedFrom(ourDid: ourDid, formerDid: peerDid)
    if !known, moved == nil {
      if try await directory.isOurGroupDid(ourDid) {
        hold(
          HeldInit(
            ourDid: ourDid, peerDid: peerDid, createdTime: createdTimeSeconds, body: body,
            heldAt: t))
        return .held
      }
      return .refusedUnknownPeer
    }
    if let moved, createdTimeSeconds * 1_000 <= moved.until { return .refusedStale }

    let applied: InitOutcome
    do {
      applied = try await transaction {
        // `known` is from before this transaction, and the device can have been removed since
        if try await isRetired(peerDid) { return .refusedUnknownPeer }
        let peer = try await store.getPeer(ourDid: ourDid, peerDid: peerDid)
        if let peer, createdTimeSeconds <= peer.lastInitTime { return .refusedStale }
        if let moved,
          try await directory.movedFrom(ourDid: ourDid, formerDid: peerDid) != moved
        {
          return .refusedStale
        }
        if let moved, try await directory.isTaken(peerDid, besides: moved.conversationId) {
          return .refusedUnknownPeer
        }
        let taken = initTakenAt.withLock { taken in
          [peerDid, moved?.peerDid].compactMap { $0 }
            .compactMap { taken[PairKey(ourDid: ourDid, peerDid: $0)] }.max()
        }
        if let taken, t - taken < AppConstants.Ratchet.initFailedMinInterval.wholeMilliseconds {
          return .refusedRateLimited
        }
        // A first frame is owed from the moment the session exists, so the sender of the init has
        // a session even when we have nothing to send it. A peer on the key we hold, that says it
        // lost messages, is owed the resend. Another key is a new device: it is owed no history,
        // whatever the reason and whatever `have_until` says.
        let newKey = moved != nil || (peer?.peerIk.map { $0 != bundle.ik } ?? false)
        if let moved {
          // What is left under the former DID goes as well, so nothing it owed reaches the new
          // device
          for did in [moved.peerDid, peerDid] {
            try await store.deleteSessionsOf(ourDid: ourDid, peerDid: did)
            try await store.deletePeer(ourDid: ourDid, peerDid: did)
          }
          try await directory.moveBack(moved, to: peerDid)
        }
        try await noteReturn(
          ourDid: ourDid, peerDid: peerDid,
          sessions: try await store.sessionsOf(ourDid: ourDid, peerDid: peerDid))
        let owed = Owed(
          hello: true, resend: !newKey && (reason == .restored || reason == .failed),
          haveUntil: !newKey && body.has("have_until") ? body.optLong("have_until") : nil)
        try await makeOutbound(
          ourDid: ourDid, peerDid: peerDid, bundle: bundle, replace: true,
          lastInitTime: createdTimeSeconds, owed: owed)
        if newKey {
          try await newIdentityKey(ourDid: ourDid, peerDid: peerDid, body: body)
          try await directory.peerRestoredDevice(ourDid: ourDid, peerDid: peerDid, at: t)
          guard let moved else { return .acceptedNewKey }
          onMovedBack(moved.peerDid)
          return .acceptedFormerDid
        }
        return .accepted
      }
    } catch let error as RatchetCryptoError where error.refusesBundle {
      // The engine refuses the bundle itself (a low-order X25519 key or a malformed key), and the
      // transaction wrote nothing. The same init is refused again, so it is answered as malformed
      // and not redelivered.
      return .refusedMalformed
    }
    if [.refusedStale, .refusedRateLimited, .refusedUnknownPeer].contains(applied) {
      return applied
    }
    initTakenAt.withLock { $0[PairKey(ourDid: ourDid, peerDid: peerDid)] = t }
    emit(SessionReady(ourDid: ourDid, peerDid: peerDid))
    return applied
  }

  /// What an accepted `init` with another identity key than the pinned one changes besides the
  /// key, in the transaction of the key (navia's `docs/protocol.md`, 4.10 and 7.6). On the link
  /// pair to the main device it is "main device replaced": the pair is blocked until the person
  /// confirms. For a root it starts a new list generation with the list the `init` carries.
  private func newIdentityKey(ourDid: String, peerDid: String, body: JSONObject) async throws {
    guard let deviceStore else { return }
    if try await deviceStore.markMainReplaced(ourLinkDid: ourDid, mainLinkDid: peerDid) { return }
    let devices = DeviceDirectory(store: deviceStore)
    // Our own root has no generation of its own to start: its list is ours
    guard try await devices.rootOf(peerDid) == peerDid,
      try await devices.rootOf(ourDid) != peerDid,
      try await deviceStore.list(root: peerDid)?.own != true,
      let deviceIntake
    else { return }
    try await deviceIntake.startGeneration(
      ourDid: ourDid, root: peerDid, blob: RatchetWire.devices(ofInitBody: body))
  }

  private func isRetired(_ did: String) async throws -> Bool {
    try await deviceStore?.device(did)?.retiredAt != nil
  }

  private func isKnownPeer(ourDid: String, peerDid: String) async throws -> Bool {
    if try await store.getPeer(ourDid: ourDid, peerDid: peerDid) != nil { return true }
    return try await directory.isKnownPeer(ourDid: ourDid, peerDid: peerDid)
  }

  private func hold(_ init: HeldInit) {
    heldInits.withLock { held in
      let cutoff = now - AppConstants.Ratchet.heldInitTTL.wholeMilliseconds
      held.removeAll { $0.heldAt < cutoff }
      if held.count >= AppConstants.Ratchet.maxHeldInits { held.removeFirst() }
      held.append(`init`)
    }
  }

  /// How many `init`s are held, for the tests.
  var heldInitCount: Int { heldInits.withLock { $0.count } }

  /// Re-checks the held `init`s of group DID `ourDid` after a roster was written: each whose
  /// sender is a member now is applied, the rest stay until they expire. Held `init`s are in
  /// memory only; a lost one is asked for again by the peer's next undecryptable frame.
  public func recheckHeldInits(_ ourDid: String) async throws {
    let candidates = heldInits.withLock { held in
      let cutoff = now - AppConstants.Ratchet.heldInitTTL.wholeMilliseconds
      held.removeAll { $0.heldAt < cutoff }
      return held.filter { $0.ourDid == ourDid }
    }
    for candidate in candidates {
      guard try await directory.isKnownPeer(ourDid: candidate.ourDid, peerDid: candidate.peerDid)
      else { continue }
      heldInits.withLock { held in
        held.removeAll {
          $0.ourDid == candidate.ourDid && $0.peerDid == candidate.peerDid
            && $0.createdTime == candidate.createdTime && $0.heldAt == candidate.heldAt
        }
      }
      _ = try await acceptInit(
        ourDid: candidate.ourDid, peerDid: candidate.peerDid,
        createdTimeSeconds: candidate.createdTime, body: candidate.body)
    }
  }
}
