import Foundation
import NyxDomain
import NyxFoundation
import NyxProtocol

/// What the control plane and the AUTH need from Navia: packing a plaintext for the mediator, as one
/// authcrypted frame with no forward. The two calls nyx-android's `MediatorControlClient` and
/// `WebSocketManager` make on its `NaviaManager`, `packDirect` and `packDirectIfOpen`.
///
/// NyxNavia's `NaviaManager` is the app's. Navia being closed is an answer, not an error, so that
/// this module reads it without knowing Navia's error types.
public protocol MediatorFramePacking: Sendable {
  /// Packs `plaintext` from `from` to `to`, the mediator, as a direct frame.
  ///
  /// - Parameter openNavia: true to open Navia first when it is closed, as `packDirect` does;
  ///   false to pack on the Navia that is open right now and never open it, as
  ///   `packDirectIfOpen` does, so a pack after the app lock closed Navia does not reopen the
  ///   store behind the login screen.
  /// - Returns: the packed frame, or `.naviaClosed` when Navia is not open (with `openNavia`
  ///   false) or cannot be opened (with it true).
  /// - Throws: what the pack throws; `CancellationError` when the calling task is cancelled.
  func packDirect(_ plaintext: String, from: String, to: String, openNavia: Bool) async throws
    -> MediatorPack
}

/// What a call signal from a mailbox DID needs from Navia: its inner frame to the peer, packed from
/// the mailbox account. `MediatorFramePacking.packDirect` refuses a mailbox DID, since nothing from
/// one may go on the main socket; this frame travels in a `call-relay` on the mailbox's own link.
public protocol MailboxPeerPacking: Sendable {
  /// Packs `plaintext` from the mailbox `from` to the peer `to` as a direct frame, on the Navia
  /// that is open right now; `.naviaClosed` when it is not.
  ///
  /// - Throws: what the pack throws, a `from` that is no mailbox included.
  func packMailboxPeerDirect(_ plaintext: String, from: String, to: String) async throws
    -> MediatorPack
}

/// The outcome of `MediatorFramePacking.packDirect(_:from:to:openNavia:)`.
public enum MediatorPack: Sendable, Equatable, CustomStringConvertible {
  /// The packed frame.
  case packed(String)

  /// Navia is closed, as behind the app lock; nothing was packed.
  case naviaClosed

  /// The case, never the frame.
  public var description: String {
    switch self {
    case .packed(let frame): "packed(\(frame.utf8.count) bytes)"
    case .naviaClosed: "naviaClosed"
    }
  }
}

/// What a call's ring needs from Navia: the token two pairwise DIDs share, and the verifier of it
/// that the mediator is given (`docs/protocols/calls.md`, "Mediator control plane"). Navia being
/// closed is an answer, as with `MediatorFramePacking`.
public protocol CallRingAuthority: Sendable {
  /// The 32-byte token that rings `peerDid` from `ownDid`; nil when Navia is not open. It never
  /// opens Navia.
  ///
  /// - Throws: what the derivation throws; `CancellationError` when the calling task is cancelled.
  func ringToken(ownDid: String, peerDid: String) async throws -> Data?

  /// The 32-byte verifier of the token that rings `ownDid` from `peerDid`; nil when Navia is not
  /// open. It never opens Navia.
  ///
  /// - Throws: what the derivation throws; `CancellationError` when the calling task is cancelled.
  func ringVerifier(ownDid: String, peerDid: String) async throws -> Data?
}

/// The write the control client needs from the socket manager: nyx-android's
/// `WebSocketManager.sendOnConnection`.
public protocol MediatorConnectionWriter: Sendable {
  /// Writes `frame` on the connection `connectionID` only, through the frame budget
  /// (`FrameBudget.check`), the way every frame the app writes goes.
  ///
  /// - Returns: false, with nothing written, when that connection is no longer the socket's, or
  ///   the socket refused the frame (closing, or its queue full).
  /// - Throws: `FrameTooLargeError` for a frame over the budget, with nothing written.
  func sendOnConnection(_ connectionID: Int, frame: String) async throws -> Bool

  /// A control request written on `connectionID` got no answer in time: asks the socket manager
  /// to probe that connection, so a socket gone half open is redialled. Returns at once; nothing
  /// happens in the background or for a connection that is no longer the current one.
  func probeAfterControlTimeout(_ connectionID: Int)
}

/// What the socket manager needs from Navia beyond packing: the socket DID's generation, the
/// unpack of an inbound frame and the store probe. The three calls nyx-android's
/// `WebSocketManager` makes on its `NaviaManager` besides the packs: `generateDid`,
/// `unpackMessageIfOpen` and `getIfOpen`.
///
/// NyxNavia's `NaviaManager` is the app's. As with `MediatorFramePacking`, a closed Navia is an
/// answer of the unpack, and the unpack classifies its own failures, so that this module settles a
/// frame without knowing Navia's error types.
public protocol MediatorSocketNavia: Sendable {
  /// A new DID for `uri` with `routingKeys`, opening Navia when it is closed: the socket DID, which
  /// the dial generates on first use.
  ///
  /// - Throws: what the generation throws; `CancellationError` when the calling task is
  ///   cancelled.
  func generateDid(uri: String, routingKeys: [String]) async throws -> String

  /// Unpacks `packedMessage` on the Navia that is open right now, never opening it, so an inbound
  /// frame after the app lock closed Navia does not reopen the store behind the login screen.
  ///
  /// - Returns: the message; `.naviaClosed` when Navia is not open; `.failed` with the failure's
  ///   kind and name for any other failure.
  /// - Throws: `CancellationError` when the calling task is cancelled, or when the unpack raised
  ///   one of its own.
  func unpackIfOpen(_ packedMessage: String) async throws -> MediatorUnpack

  /// Reads the entry `key` of `category` on the Navia that is open right now, never opening it:
  /// the store probe, which the app keeps absent, so a store that answers returns "".
  ///
  /// - Throws: whatever keeps the store from answering, a closed Navia included;
  ///   `CancellationError` when the calling task is cancelled.
  func getIfOpen(category: String, key: String) async throws -> String

  /// Whether `did` is one of the whistle accounts on the Navia that is open right now, never
  /// opening it: the verdict that keeps a delivery on the socket its DID belongs to
  /// (`WebSocketManager`'s cross-socket wall).
  ///
  /// - Throws: whatever keeps the registry from being read; `CancellationError` when the calling
  ///   task is cancelled.
  func whistleVerdictIfOpen(_ did: String) async throws -> WhistleDidVerdict
}

/// What `MediatorSocketNavia.whistleVerdictIfOpen(_:)` found.
public enum WhistleDidVerdict: Sendable, Equatable {
  /// The DID is a whistle account.
  case whistle

  /// The DID is not a whistle account.
  case notWhistle

  /// Navia is closed, as behind the app lock; nothing was read.
  case naviaClosed
}

/// The outcome of `MediatorSocketNavia.unpackIfOpen(_:)`.
public enum MediatorUnpack: Sendable, Equatable, CustomStringConvertible {
  /// The frame's message.
  case unpacked(UnpackedMessage)

  /// Navia is closed, as behind the app lock; nothing was unpacked. Says nothing about the frame.
  case naviaClosed

  /// The unpack failed with `failure`.
  case failed(MediatorUnpackFailure)

  /// The case, never the message.
  public var description: String {
    switch self {
    case .unpacked: "unpacked"
    case .naviaClosed: "naviaClosed"
    case .failed(let failure): "failed(\(failure))"
    }
  }
}

/// How an unpack failed, as the socket manager settles the frame: nyx-android tells the kinds
/// apart by the exception's class.
public struct MediatorUnpackFailure: Sendable, Hashable, CustomStringConvertible {
  /// What a failure says about the frame.
  public enum Kind: Sendable, Hashable {
    /// A fault of the frame itself, which no redelivery changes: Navia's unpacking error
    /// (malformed, a wrong signature, addressed to keys this store does not hold, unsupported
    /// crypto) and its sender-not-proven verdict.
    case frameFault

    /// A verdict of this device's clock on the frame: it is expired, or was created more than a day
    /// ahead. The frame may be fine and the clock wrong, so it is settled only on an authenticated
    /// connection (`WebSocketManager.settleUnpackFailure`).
    case timeVerdict

    /// Every other failure, which may clear: a store or I/O failure, a runtime failure inside
    /// Navia, a panic at the FFI, or a failure from outside Navia.
    case other
  }

  public let kind: Kind

  /// The failure's name for a log line: its case or type, never its message, which can quote a
  /// DID, a key or the frame.
  public let name: String

  /// The failure's number in the diagnostic log (`Diag.naviaErr`).
  public let diagErr: Int

  public init(kind: Kind, name: String, diagErr: Int = 0) {
    self.kind = kind
    self.name = name
    self.diagErr = diagErr
  }

  public var description: String { name }
}

/// Where a row of the inbound journal stands.
public enum InboxState: String, Sendable, Hashable, CaseIterable {
  /// Written, handlers not yet run to the end; the row is replayed at the next session start.
  case pending = "PENDING"
  /// The handlers ran to the end; the row keeps only its keys.
  case done = "DONE"
  /// The handlers failed `AppConstants.WebSocket.inboxMaxHandlerAttempts` times; the frame is given
  /// up on.
  case dead = "DEAD"
}

/// One inbound frame the socket manager has taken in, from the moment it is unpacked until its
/// handlers have run and its delivery is ACKed: a row of the inbound journal, nyx-android's
/// `InboxJournalEntity`.
///
/// Two keys, both unique: `frameDigest`, the SHA-256 of the frame as the mediator stored it
/// (`FrameDigest`), and (`senderDid`, `messageId`). A description names the state and the counts
/// only: the digest, the DIDs, the id and the payload are the metadata this app protects.
public struct InboxRow: Sendable, Hashable, CustomStringConvertible, CustomDebugStringConvertible {
  public var frameDigest: String
  public var senderDid: String
  public var messageId: String
  /// The document the handlers read; nil once the row is `DONE` or `DEAD`.
  public var payload: String?
  public var state: InboxState
  /// How many runs of the handlers this row has had: a run is counted when it starts, and given
  /// back when the session closed under it.
  public var attempts: Int
  /// When the row was written, milliseconds since 1970 on the wall clock.
  public var receivedAt: Int64

  public init(
    frameDigest: String,
    senderDid: String,
    messageId: String,
    payload: String?,
    state: InboxState,
    attempts: Int = 0,
    receivedAt: Int64
  ) {
    self.frameDigest = frameDigest
    self.senderDid = senderDid
    self.messageId = messageId
    self.payload = payload
    self.state = state
    self.attempts = attempts
    self.receivedAt = receivedAt
  }

  public var description: String {
    "InboxRow(state=\(state.rawValue), attempts=\(attempts), hasPayload=\(payload != nil))"
  }

  public var debugDescription: String { description }
}

/// What `InboxJournaling.admit(_:)` found: the journal `row` of the frame, and whether this call
/// wrote it.
public struct InboxAdmission: Sendable, Hashable {
  /// The row as the call left it: a `PENDING` row is claimed for a run of the handlers, so its
  /// attempts include this run; a row given up on in the call is `DEAD`.
  public var row: InboxRow
  /// True when the frame was not in the journal and this call inserted its `PENDING` row.
  public var isNew: Bool

  public init(row: InboxRow, isNew: Bool) {
    self.row = row
    self.isNew = isNew
  }
}

/// The inbound journal the socket manager keeps every frame in until its handlers have run: the
/// calls nyx-android's `WebSocketManager` makes on its `InboxJournalDao`. Each call is atomic, and
/// `admit(_:)`, `claim(_:)` and `recordFailure(_:)` read and write in one transaction.
///
/// A state change applies only to a `PENDING` row, so a late call can neither revive a `DONE` row
/// nor undo a `DEAD` one. `attempts` counts the runs of the handlers started, not the runs that
/// failed: a run that never returns still spends its attempt, and a run that ends only because the
/// session closed under it gives it back (`releaseAttempt(_:)`).
public protocol InboxJournaling: Sendable {
  /// Takes a frame in for a run of the handlers: returns the row it already has, or writes
  /// `candidate` as its `PENDING` row, and claims the run. A frame already there is found by its
  /// digest, or by its (sender, message id) when the same sender packed the same message again; a
  /// `DONE` or `DEAD` row found keeps its state, and a `PENDING` one is the frame's retry.
  func admit(_ candidate: InboxRow) async throws -> InboxAdmission

  /// Counts a run of the handlers on the row `digest`, before any handler acts. A `PENDING` row
  /// whose attempts are all spent is marked `DEAD` instead.
  ///
  /// - Returns: The row as it stands afterwards, or nil when there is none.
  func claim(_ digest: String) async throws -> InboxRow?

  /// Every `PENDING` row, in the order the frames were taken in.
  func pending() async throws -> [InboxRow]

  /// `DONE`: the handlers ran to the end. Drops the payload.
  ///
  /// - Returns: 1 when a `PENDING` row changed.
  func markDone(_ digest: String) async throws -> Int

  /// Settles a run of the handlers that failed on the `PENDING` row `digest`: the row goes `DEAD`
  /// once its attempts are spent.
  ///
  /// - Returns: The row as it stands afterwards, or nil when it is no longer `PENDING`.
  func recordFailure(_ digest: String) async throws -> InboxRow?

  /// Gives back the attempt of a run that said nothing about the frame.
  ///
  /// - Returns: 1 when a `PENDING` row changed.
  func releaseAttempt(_ digest: String) async throws -> Int

  /// Deletes the `DONE` and `DEAD` rows taken in strictly before `cutoffMillis`; a `PENDING` row is
  /// never deleted.
  ///
  /// - Returns: How many rows were deleted.
  func pruneSettled(before cutoffMillis: Int64) async throws -> Int
}

/// A frame of the ratchet layer, read off the outer message of a peer frame (type
/// `navia-ratchet/1.0/msg`): nyx-android's `RatchetFrame`. Its description names the size of the
/// ciphertext only.
public struct RatchetFrame: Sendable, Hashable, CustomStringConvertible {
  /// The DID of ours the frame is addressed to: the first of the outer message's `to`.
  public var ourDid: String
  /// The proven sender of the outer message.
  public var peerDid: String
  /// Every recipient of the outer message.
  public var to: [String]
  /// The Olm ciphertext; empty when the outer body is not `{v: 1, ct}`.
  public var ct: Data
  /// The journal key of the frame (`FrameDigest`).
  public var frameDigest: String
  /// The outer `created_time` in seconds, what decides a stale pre-reset frame.
  public var createdTimeSeconds: Int64
  /// The signed device list the outer body carries in band (a linked device's first pre-key
  /// message), unread.
  public var devices: Data?

  public init(
    ourDid: String, peerDid: String, to: [String], ct: Data, frameDigest: String,
    createdTimeSeconds: Int64, devices: Data? = nil
  ) {
    self.ourDid = ourDid
    self.peerDid = peerDid
    self.to = to
    self.ct = ct
    self.frameDigest = frameDigest
    self.createdTimeSeconds = createdTimeSeconds
    self.devices = devices
  }

  public var description: String { "RatchetFrame(ct=\(ct.count) bytes)" }
}

/// Why a ratchet frame reached no handler.
public enum RatchetDropReason: String, Sendable, Hashable, CaseIterable {
  /// The key was used or discarded: a duplicate or a frame too old.
  case duplicate = "DUPLICATE"
  /// Sent before our newest session with the peer: a stale pre-reset frame.
  case stale = "STALE"
  /// No session opened it; a reset was asked for.
  case resetRequested = "RESET_REQUESTED"
  /// The pre-key message names another identity key than the pinned one.
  case mismatchedIdentityKey = "MISMATCHED_IDENTITY_KEY"
  /// Not decodable, a low-order key, or an inner message that breaks the id rule.
  case malformed = "MALFORMED"
  /// A pickle that does not open: a local fault.
  case localFault = "LOCAL_FAULT"
}

/// What `RatchetReceiving.receive(_:candidate:document:)` did with a frame.
public enum RatchetReceiveOutcome: Sendable, Hashable {
  /// The frame decrypted (or was a redelivery) and is in the journal as the admission's row.
  case admitted(InboxAdmission)
  /// The frame is settled without a handler: ACK it.
  case dropped(RatchetDropReason)
}

/// What the inbound pipeline asks of the ratchet layer: opening a frame of type
/// `navia-ratchet/1.0/msg` inside the journal transaction (navia's `docs/protocol.md`).
/// NyxData implements it over the sessions and the journal, which this module does not see.
public protocol RatchetReceiving: Sendable {
  /// Opens `frame` and journals it, in one transaction: finds the frame in the journal, or
  /// decrypts it, stores the session (and the account, for a pre-key message that used a one-time
  /// key), pins the peer's identity key when none is pinned, and admits the journal row built from
  /// the inner message by `document`. A frame already journaled is never decrypted again.
  ///
  /// - Parameters:
  ///   - candidate: the row the frame would get, with its digest and receive time; its message id
  ///     and payload are replaced by the inner message's.
  ///   - document: the handler document of the inner message.
  /// - Throws: any failure that leaves the frame for the mediator to redeliver; the transaction
  ///   rolled back.
  func receive(
    _ frame: RatchetFrame, candidate: InboxRow,
    document: @Sendable (RatchetWire.Inner) -> String
  ) async throws -> RatchetReceiveOutcome

  /// Applies the device list `frame` carries in band, and says whether the frame may be opened:
  /// false for a frame from a device its root removed, or from a DID the list it carries does not
  /// name (navia's `docs/protocol.md`, 7.6). A frame is dropped and never answered then.
  func admits(_ frame: RatchetFrame) async throws -> Bool

  /// The root `did` is a device of, or `did` itself when no current list names it.
  func rootOf(_ did: String) async throws -> String
}

extension RatchetReceiving {
  /// A layer with no devices admits every frame, and every DID is its own root.
  public func admits(_ frame: RatchetFrame) async throws -> Bool { true }

  public func rootOf(_ did: String) async throws -> String { did }
}

/// What one advertise of one of our DIDs says, worked out from what the database holds at the
/// moment the writer asks: nyx-android's `ReceiveDidAttributesReader`, which the data layer
/// implements (`ReceiveDidAttributesReader` in NyxData) over the stores this module does not see.
public protocol ReceiveDidAttributesReading: Sendable {
  /// The attributes of an advertise of `did` for `request`, or nil when there is nothing to send:
  /// a DID the pass listed that its source no longer holds, since the change that removed it sent
  /// its own advertise.
  func attributesFor(_ did: String, request: AdvertiseRequest) async throws -> AdvertiseAttrs?
}

/// The advertise writer as the repositories call it: `MediatorAuthAdvertiser`, which the routing
/// repository and the invite, whistle and group repositories take through this port.
public protocol MediatorAdvertising: Sendable {
  /// Whether an advertise written now carries attributes (`MediatorAuthAdvertiser.carriesAttributes()`).
  func carriesAttributes() -> Bool

  /// Advertises `did` for `request` and waits up to `timeout` for the mediator's answer
  /// (`MediatorAuthAdvertiser.advertise(_:request:timeout:)`).
  ///
  /// - Throws: `CancellationError` only.
  func advertise(_ did: String, request: AdvertiseRequest, timeout: Duration) async throws
    -> AppResult<Void>

  /// Advertises `did` after a change, in the background, and returns at once
  /// (`MediatorAuthAdvertiser.advertiseLater(_:)`).
  func advertiseLater(_ did: String)

  /// `advertiseLater(_:)` for many DIDs, one after another
  /// (`MediatorAuthAdvertiser.advertiseLater(inTurn:)`).
  func advertiseLater(inTurn dids: [String])
}

extension MediatorAdvertising {
  /// `advertise(_:request:timeout:)` with the shared 30 s AUTH wait
  /// (`AppConstants.Mediator.authAckTimeout`), which every caller uses.
  public func advertise(_ did: String, request: AdvertiseRequest) async throws
    -> AppResult<Void>
  {
    try await advertise(did, request: request, timeout: AppConstants.Mediator.authAckTimeout)
  }
}
