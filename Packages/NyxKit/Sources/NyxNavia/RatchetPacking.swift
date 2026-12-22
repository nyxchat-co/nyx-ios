import Foundation
import NyxFoundation
import NyxProtocol

/// A send that found no session for the pair: the copy waits (`AWAITING_SESSION`), it does not
/// fail.
public struct RatchetNoSessionError: Error, Sendable, Hashable, NameOnlyError,
  CustomStringConvertible
{
  public init() {}

  public var failureName: String { "RatchetNoSessionError" }

  public var description: String { "no ratchet session" }
}

/// The message a pack hands to Navia: the ratchet's outer message for a peer message, or the
/// message as it came for a type that goes bare.
public struct RatchetOutbound: Sendable, Hashable {
  public let id: String
  public let type: String
  public let body: String
  /// The time the message was written, set for a resend or a replay; it goes into the inner
  /// message, so the receiver can store the message where it was written.
  public let sentAt: Int64?

  public init(id: String, type: String, body: String, sentAt: Int64? = nil) {
    self.id = id
    self.type = type
    self.body = body
    self.sentAt = sentAt
  }
}

/// What `NaviaManager` asks of the ratchet layer (navia's `docs/protocol.md`): it wraps every
/// peer pack, and holds the few calls that need the manager's own DIDs and groups. The sessions
/// themselves live in NyxData, which implements this; the port keeps NyxNavia free of the
/// database.
public protocol RatchetPacking: Sendable {
  /// `message` as Navia packs it: unchanged for a type that goes bare
  /// (`RatchetWire.bareSendTypes`), the outer ratchet message for every other. The session blob is
  /// committed before this returns, so the frame Navia packs next carries a key that is already
  /// spent in the database.
  ///
  /// - Throws: `RatchetNoSessionError` when the pair has no session, after asking the peer for one
  ///   (`RatchetService.requestReset`, rate-limited); `RatchetCryptoError` when the engine refuses.
  func seal(_ message: RatchetOutbound, from: String, to: String) async throws -> RatchetOutbound

  /// The DID this device sends from for our root `did`: its own device DID on a linked device, and
  /// `did` itself on the main device and on an account with one device.
  func senderDid(forRoot did: String) async throws -> String

  /// Whether a message from `from` to `to` has to wait because the pair has no session.
  func awaits(from: String, to: String) async throws -> Bool

  /// Drops the account, sessions and pinned peer keys of `did`, whose keys were deleted.
  func forget(did: String) async throws

  /// A bundle a peer starts a session with `did` from.
  func mintBundle(did: String) async throws -> PeerBundle

  /// Starts the outbound session to `peerDid` from its `bundle`.
  func startOutbound(ourDid: String, peerDid: String, bundle: PeerBundle) async throws

  /// Moves the pair of `ourDid` from `oldPeerDid` to `newPeerDid`, whose `bundle` starts a new
  /// outbound session, in one transaction with `alongside` (`RatchetService.rebindPeer`).
  func rebindPeer(
    ourDid: String, oldPeerDid: String, newPeerDid: String, bundle: PeerBundle,
    alongside: @Sendable () async throws -> Void
  ) async throws

  /// Asks each of `memberDids` greater than `ourGroupDid` for a session, and applies the held
  /// `init`s of members the roster lists now.
  func peersAdded(ourGroupDid: String, memberDids: [String]) async throws

  /// Drops the sessions and pinned keys of `memberDids` under `ourGroupDid`.
  func peersRemoved(ourGroupDid: String, memberDids: [String]) async throws
}

/// A ratchet call on a manager built without a ratchet layer, which only a test does.
public struct RatchetLayerMissingError: Error, Sendable, Hashable, NameOnlyError {
  public init() {}

  public var failureName: String { "RatchetLayerMissingError" }
}

/// `NaviaManager.packSelfProbeIfOpen` was given a message that is not a trust-ping: the one type
/// it packs bare.
public struct SelfProbeTypeError: Error, Sendable, Hashable, NameOnlyError {
  public init() {}

  public var failureName: String { "SelfProbeTypeError" }
}

/// An outbound Olm session could not be started from a peer's bundle.
public struct RatchetSessionNotStartedError: Error, Sendable, Hashable, NameOnlyError {
  public init() {}

  public var failureName: String { "RatchetSessionNotStartedError" }
}
