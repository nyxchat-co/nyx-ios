import Foundation
import GRDB

/// The pairwise Olm account of one DID of ours (navia's `docs/protocol.md`), a row of
/// `ratchet_accounts`: nyx-android's `RatchetAccountEntity`
/// (`data/local/database/entity/RatchetEntities.kt`). One account per own DID, never one per app,
/// so two contacts cannot link our pairwise DIDs by a shared identity key.
///
/// `account` is the account blob of Navia's `RatchetEngine`: a vodozemac pickle sealed under the
/// device-bound pickle key. The table is never exported or transferred (`ExportScope`): a restored
/// device mints new accounts and says so with an `init`.
///
/// Its description names the size of the blob only.
public struct RatchetAccountRecord: Codable, Sendable, Hashable, FetchableRecord,
  PersistableRecord, CustomStringConvertible, CustomDebugStringConvertible
{
  public static let databaseTableName = "ratchet_accounts"

  public var ourDid: String
  public var account: Data
  /// When the account was made, in milliseconds since 1970.
  public var createdAt: Int64

  public init(ourDid: String, account: Data, createdAt: Int64) {
    self.ourDid = ourDid
    self.account = account
    self.createdAt = createdAt
  }

  /// The columns, under Room's names.
  enum CodingKeys: String, CodingKey, CaseIterable {
    case ourDid = "our_did"
    case account
    case createdAt = "created_at"
  }

  public var description: String { "RatchetAccountRecord(account=\(account.count) bytes)" }

  public var debugDescription: String { description }
}

/// One Olm session between `ourDid` and `peerDid`, a row of `ratchet_sessions`: nyx-android's
/// `RatchetSessionEntity`. At most `AppConstants.Ratchet.maxSessionsPerPair` rows per pair: a send
/// uses the one that most recently decrypted something, else the newest, so two simultaneous
/// `init`s make two sessions and that rule converges them.
///
/// `sessionId` is the id both sides compute alike and `session` the session blob, sealed like
/// `RatchetAccountRecord.account`. `createdAt` is when this device made the session and
/// `lastRxAt` when it last decrypted a message, both in milliseconds since 1970, the latter 0 when
/// it never has.
///
/// Its description names the size of the blob and the two times only.
public struct RatchetSessionRecord: Codable, Sendable, Hashable, FetchableRecord,
  PersistableRecord, CustomStringConvertible, CustomDebugStringConvertible
{
  public static let databaseTableName = "ratchet_sessions"

  public var sessionId: String
  public var ourDid: String
  public var peerDid: String
  public var session: Data
  public var createdAt: Int64
  public var lastRxAt: Int64

  public init(
    sessionId: String, ourDid: String, peerDid: String, session: Data, createdAt: Int64,
    lastRxAt: Int64
  ) {
    self.sessionId = sessionId
    self.ourDid = ourDid
    self.peerDid = peerDid
    self.session = session
    self.createdAt = createdAt
    self.lastRxAt = lastRxAt
  }

  /// The columns, under Room's names.
  enum CodingKeys: String, CodingKey, CaseIterable {
    case sessionId = "session_id"
    case ourDid = "our_did"
    case peerDid = "peer_did"
    case session
    case createdAt = "created_at"
    case lastRxAt = "last_rx_at"
  }

  public var description: String {
    "RatchetSessionRecord(session=\(session.count) bytes, createdAt=\(createdAt), lastRxAt=\(lastRxAt))"
  }

  public var debugDescription: String { description }
}

/// What this DID of ours knows about one peer DID, a row of `ratchet_peers`: nyx-android's
/// `RatchetPeerEntity`. The pinned identity key and the `init` clocks.
///
/// The identity key is learned from exactly one of the QR or invite bundle, a proven `init`, or
/// the first pre-key message under a proven envelope when none is pinned; once pinned it changes
/// only through a proven `init` (navia's `docs/protocol.md`).
///
/// - `peerIk`: the pinned identity key (32 bytes), nil until one is learned.
/// - `lastInitTime`: the outer `created_time` (seconds) of the newest `init` taken from the peer, 0
///   when none: a replayed or older `init` is refused by it.
/// - `initSentAt`: when this device last sent the peer an `init` (milliseconds), 0 when never: the
///   rate limit of the failure resets.
/// - `resendOwed`: whether the messages the peer may have lost are still to be sent again: set in
///   the transaction that made the session after an `init` that says so (or after the pre-key
///   message that answers one of ours), cleared once the resend has run, so a process that dies in
///   between still owes it at the next connect.
/// - `resendHaveUntil`: what the peer said it still holds up to (milliseconds) for that resend,
///   nil when it named nothing.
/// - `helloOwed`: whether the peer is still to be handed its session with a first frame: set with
///   the session an accepted `init` made, cleared once the frame is acknowledged.
///
/// Its description shows no DID and no key.
public struct RatchetPeerRecord: Codable, Sendable, Hashable, FetchableRecord, PersistableRecord,
  CustomStringConvertible, CustomDebugStringConvertible
{
  public static let databaseTableName = "ratchet_peers"

  public var ourDid: String
  public var peerDid: String
  public var peerIk: Data?
  public var lastInitTime: Int64
  public var initSentAt: Int64
  public var resendOwed: Bool
  public var resendHaveUntil: Int64?
  public var helloOwed: Bool

  public init(
    ourDid: String, peerDid: String, peerIk: Data?, lastInitTime: Int64, initSentAt: Int64,
    resendOwed: Bool = false, resendHaveUntil: Int64? = nil, helloOwed: Bool = false
  ) {
    self.ourDid = ourDid
    self.peerDid = peerDid
    self.peerIk = peerIk
    self.lastInitTime = lastInitTime
    self.initSentAt = initSentAt
    self.resendOwed = resendOwed
    self.resendHaveUntil = resendHaveUntil
    self.helloOwed = helloOwed
  }

  /// The columns, under Room's names.
  enum CodingKeys: String, CodingKey, CaseIterable {
    case ourDid = "our_did"
    case peerDid = "peer_did"
    case peerIk = "peer_ik"
    case lastInitTime = "last_init_time"
    case initSentAt = "init_sent_at"
    case resendOwed = "resend_owed"
    case resendHaveUntil = "resend_have_until"
    case helloOwed = "hello_owed"
  }

  public var description: String {
    "RatchetPeerRecord(pinned=\(peerIk != nil), lastInitTime=\(lastInitTime), initSentAt=\(initSentAt), resendOwed=\(resendOwed), helloOwed=\(helloOwed))"
  }

  public var debugDescription: String { description }
}
