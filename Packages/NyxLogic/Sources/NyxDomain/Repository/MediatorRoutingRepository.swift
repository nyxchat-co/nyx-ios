import NyxFoundation
import NyxProtocol

/// The mediator's routing table as this device sees it: which of our DIDs the mediator has to route
/// to this socket, and the call that puts one there.
///
/// The mediator maps every advertised DID to this device's account in `DIDS_MAP`, which lives in
/// its Postgres-backed store and survives restarts. Advertising a DID that is already mapped to
/// this account is a no-op server-side, so re-advertising is always safe.
///
/// Separate from `MediatorDidRepository`, which owns the socket DID the connection authenticates
/// with. That DID is identified by the connection AUTH on every dial and is never advertised.
public protocol MediatorRoutingRepository: Sendable {
  /// Our DID on every conversation stored in the database that can still receive, in this order:
  ///
  /// 1. our DID on every DIRECT conversation that is not CLOSED. PENDING is included, because the
  ///    scanner waits there for the inviter's INVITE-ACCEPT, except a PENDING conversation older
  ///    than the invite TTL: the inviter refuses an expired nonce, so that one can never activate;
  /// 2. our group DID in every group we belong to.
  ///
  /// Distinct, blanks dropped. Read-only.
  func conversationReceiveDids() async throws -> [String]

  /// Our group DIDs in groups we are out of, while their keys are still here. Read-only.
  func endedGroupReceiveDids() async throws -> [String]

  /// Those of `conversationReceiveDids()` whose PENDING conversation has waited for the inviter's
  /// accept longer than `age`. Read-only.
  func waitingReceiveDids(olderThan age: Duration) async throws -> [String]

  /// When each PENDING conversation of `conversationReceiveDids()` leaves it unless the inviter
  /// accepts, epoch millis.
  func scansEndAt() async throws -> [Int64]

  /// Our DID on every PENDING DIRECT conversation that `conversationReceiveDids()` left out for
  /// its age, from the moment it passes the invite TTL until `AppConstants.Mediator.attributePurge`
  /// after that. A row that ages out counts as deleted, and its DID gets the closing advertise
  /// (`docs/protocols/push.md`, "Advertise attributes and hints"); past that window the mediator
  /// holds no wake for it any more.
  ///
  /// Distinct, blanks dropped. Read-only.
  func agedOutPendingDids() async throws -> [String]

  /// Whether advertises on the current connection carry attributes, `class` and `wake`: its
  /// session lists `push/1` (`docs/protocols/push.md`, "Advertise attributes and hints"). False
  /// while there is no connection.
  func advertisesAttributes() -> Bool

  /// Advertises `did` to the mediator for `request` and returns once the mediator answers this
  /// AUTH or the shared 30 s AUTH timeout elapses. The attributes the advertise carries, on a
  /// connection whose session lists `push/1`, are read when it is written
  /// (`docs/protocols/push.md`, "Advertise attributes and hints").
  ///
  /// - Returns: `.success` on the mediator's ACK, or when there was nothing to send for `did`;
  ///   every other outcome is an `.error`.
  /// - Throws: `CancellationError` when the calling task is cancelled.
  func advertise(_ did: String, request: AdvertiseRequest) async throws -> AppResult<Void>
}
