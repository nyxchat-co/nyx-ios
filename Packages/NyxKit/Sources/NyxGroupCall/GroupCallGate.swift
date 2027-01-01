import Foundation
import NyxCallProtocol
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxNetwork
import NyxProtocol
import NyxTor
import os

/// How `gcall-open` ended.
public enum GroupCallOpenResult: Sendable, Equatable {
  /// The room stands: opened now, or opened before with the same verifier.
  case opened
  /// The room needs a `room` mark and the wallet has no token for it.
  case needsSubscription
  case rateLimited
  /// No `gcall/1` on this connection, no socket, or a refusal that repeating does not change.
  case notSupported
  case unavailable
}

/// How `POST /gcall/join` ended.
public enum GroupCallJoinResult: Sendable, Equatable {
  case granted(GroupCallJoinGrant)
  /// The room is unknown, expired or the token is wrong: one answer for all three (404).
  case gone
  /// Too many joins of late (429).
  case rateLimited
  /// The kill switch is on (503), or no route carried the request.
  case unavailable
  /// Tor does not run, so the request never left the phone.
  case notSent
}

/// The mediator side of a group call (`docs/protocols/group-calls.md`, "Mediator"): opening a room
/// with the pay-gated `gcall-open`, and the anonymous join that trades the call secret for a
/// LiveKit token and a relay-only TURN credential.
///
/// `gcall-open` goes from the DID this device speaks as in the group, on that DID's own socket (the
/// mailbox's link when the DID is a mailbox). The join is an HTTP request that carries a room, a
/// join token and a random participant id and nothing else, so the mediator learns of no account
/// that joins.
///
/// Over Tor a request goes to the onion host that answered last, and after every second failure in
/// a row to a spare, which may not be up. After a failed join or patient peek the room goes on
/// under an isolation key of its own again: Arti keeps a circuit it does not know to be dead for
/// the next request with the same key. After `keysPerRoom` keys the first one comes round again.
public final class GroupCallGate: Sendable {
  private let client: MediatorControlClient
  private let mailboxControl: (any WhistleControl)?
  private let isMailbox: @Sendable (String) async throws -> Bool
  private let bringUpMailbox: @Sendable (String) async -> Bool
  private let funding: (any PayFunding)?
  private let isPayEnforced: @Sendable () -> Bool
  private let clearnet: any GroupCallJoinRoute
  private let onion: any GroupCallJoinRoute
  private let newID: @Sendable () -> String
  private let peekBudget: Duration
  private let joinBudget: Duration
  private let state = OSAllocatedUnfairLock(initialState: State())
  private let log = NyxLog(.websocket)

  private struct State {
    /// The rooms somebody asks about.
    var held: [String: HeldRoom] = [:]
    /// The onion host that answered last.
    var answeredHost = 0
    /// The peeks that failed since an answer.
    var failedPeeks = 0
  }

  private struct HeldRoom {
    /// The call, each strip and ring that follows the room, and each request in flight.
    var holders = 0
    /// The joins and patient peeks that failed.
    var lostRequests = 0
    /// The places of the isolation keys a request went out on.
    var opened: Set<Int> = []
  }

  /// Every key has a port open until the last holder of the room lets go, and all of Tor shares the
  /// ports of one session.
  static let keysPerRoom = 8

  public init(
    client: MediatorControlClient, mailboxControl: (any WhistleControl)? = nil,
    isMailbox: @escaping @Sendable (String) async throws -> Bool = { _ in false },
    bringUpMailbox: @escaping @Sendable (String) async -> Bool = { _ in true },
    funding: (any PayFunding)? = nil, isPayEnforced: @escaping @Sendable () -> Bool = { true },
    clearnet: any GroupCallJoinRoute, onion: any GroupCallJoinRoute,
    newID: @escaping @Sendable () -> String = WireLimits.newID,
    peekBudget: Duration = .milliseconds(GroupCallLimits.peekRequestMs),
    joinBudget: Duration = .milliseconds(GroupCallLimits.joinRequestMs)
  ) {
    self.client = client
    self.mailboxControl = mailboxControl
    self.isMailbox = isMailbox
    self.bringUpMailbox = bringUpMailbox
    self.funding = funding
    self.isPayEnforced = isPayEnforced
    self.clearnet = clearnet
    self.onion = onion
    self.newID = newID
    self.peekBudget = peekBudget
    self.joinBudget = joinBudget
  }

  /// How long an open waits for a connection that lists `gcall/1`.
  static let sessionWait: Duration = .seconds(10)

  /// True when the current connection lists `gcall/1`.
  public var isOffered: Bool { client.lists(.gcall) }

  /// Opens the room of `secret` for `ourDid`, the DID this device speaks as in the group. A
  /// refusal for want of a `room` mark is paid for once, with a token of the wallet.
  public func open(secret: GroupCallSecret, ourDid: String) async -> GroupCallOpenResult {
    let members = GroupCallControl.openMembers(did: ourDid, secret: secret)
    var id = newID()
    var paid = false
    var attempts = 0
    while attempts < 3 {
      if Task.isCancelled { return .unavailable }
      attempts += 1
      let result: ControlResult
      do {
        result = try await send(members: members, id: id, from: ourDid)
      } catch {
        return .unavailable
      }
      switch result {
      case .acked, .replied: return .opened
      case .nacked(let code, _):
        switch code {
        case .replayed: return .opened
        case .staleSession: continue
        case .paymentRequired where !paid:
          paid = true
          guard let funding else { return .needsSubscription }
          switch await funding.fund([PayMark(did: ourDid, kind: .room)]) {
          case .funded:
            id = newID()
            continue
          case .noToken: return isPayEnforced() ? .needsSubscription : .unavailable
          case .unavailable: return .unavailable
          }
        case .paymentRequired: return .unavailable
        case .rateLimited: return .rateLimited
        case .forbidden, .invalid, .notCallable: return .notSupported
        default: return .unavailable
        }
      case .notSent: return .notSupported
      case .timedOut, .connectionLost: continue
      }
    }
    return .unavailable
  }

  /// Trades the secret for a grant, in one request that has `joinBudget` at most. `viaTor` sends it
  /// through the mediator's onion service: the levels that use Tor, and a mailbox's group. `failed`
  /// is how many requests of the same call got no answer in a row.
  public func join(secret: GroupCallSecret, pid: String, viaTor: Bool, failed: Int = 0) async
    -> GroupCallJoinResult
  {
    hold(secret: secret)
    defer { release(secret: secret) }
    let (result, failure) = await askForPlace(
      secret: secret, pid: pid, viaTor: viaTor, failed: failed)
    // Nobody waits for the answer of a cancelled one, which says nothing of the way
    if Task.isCancelled { return result }
    // A refusal came by a way that works
    if result == .unavailable { state.withLock { $0.held[secret.room]?.lostRequests += 1 } }
    if let failure { Diag.event(.callSetup, (.outcome, failure), (.ice, 0)) }
    return result
  }

  /// The result of one join, with the `DiagGroupJoin` of one that got no grant.
  func askForPlace(secret: GroupCallSecret, pid: String, viaTor: Bool, failed: Int = 0) async -> (
    result: GroupCallJoinResult, failure: Int?
  ) {
    do {
      let reply = try await post(
        GroupCallControl.joinBody(secret: secret, pid: pid), path: ClearnetGroupCallJoin.path,
        about: secret, viaTor: viaTor, failed: failed, within: joinBudget)
      switch reply.status {
      case 200:
        let body = String(decoding: reply.body, as: UTF8.self)
        guard let grant = GroupCallJoinGrant.parse(body: body) else {
          return (.unavailable, DiagGroupJoin.badAnswer)
        }
        return (.granted(grant), nil)
      case 404: return (.gone, DiagGroupJoin.http4xx)
      case 429: return (.rateLimited, DiagGroupJoin.http4xx)
      case 400..<500: return (.unavailable, DiagGroupJoin.http4xx)
      case 500...: return (.unavailable, DiagGroupJoin.http5xx)
      default: return (.unavailable, DiagGroupJoin.badAnswer)
      }
    } catch {
      log.debug("Group call join not carried: \(errorTypeName(error))")
      if Self.neverLeft(error) { return (.notSent, DiagGroupJoin.torNotRunning) }
      if case GroupCallJoinRouteError.timedOut = error {
        return (.unavailable, DiagGroupJoin.timedOut)
      }
      return (.unavailable, DiagGroupJoin.noAnswer)
    }
  }

  /// Whether a request ended with `error` before the phone sent it.
  private static func neverLeft(_ error: any Error) -> Bool {
    switch error {
    case GroupCallJoinRouteError.torNotReady, is TorNotRunningError, is TorEngineError: true
    default: false
    }
  }

  /// `body` on the route of the level, answered within `budget`. `failed` is how many requests like
  /// it failed in a row.
  private func post(
    _ body: Data, path: String, about secret: GroupCallSecret, viaTor: Bool, failed: Int,
    within budget: Duration
  ) async throws -> GroupCallJoinReply {
    let route = viaTor ? onion : clearnet
    let (host, key) = state.withLock { state in
      let place = (state.held[secret.room]?.lostRequests ?? 0) % Self.keysPerRoom
      if viaTor { state.held[secret.room]?.opened.insert(place) }
      return (
        state.answeredHost + Self.spare(after: failed, of: route.hosts),
        Self.isolationKey(of: secret, place: place)
      )
    }
    let reply = try await withTimeoutOrNil(budget, clock: ContinuousClock()) {
      try await route.post(body, path: path, host: host, isolation: key)
    }
    guard let reply else { throw GroupCallJoinRouteError.timedOut }
    if viaTor, [200, 404, 429].contains(reply.status) {
      state.withLock { $0.answeredHost = host }
    }
    return reply
  }

  /// How many places after the host that answered last the request after `failed` others goes:
  /// none, but for each third one.
  private static func spare(after failed: Int, of hosts: Int) -> Int {
    guard hosts > 1, failed % 3 == 2 else { return 0 }
    return 1 + failed / 3 % (hosts - 1)
  }

  /// One of the Tor circuits that the join and the peeks of `secret`'s room share, and nothing else
  /// does.
  private static func isolationKey(of secret: GroupCallSecret, place: Int) -> String {
    "nyx-gcall-" + secret.room + (place > 0 ? "-\(place)" : "")
  }

  /// Takes a hold on the circuit of the room of `secret`, given back with `release(secret:)`.
  public func hold(secret: GroupCallSecret) {
    state.withLock { $0.held[secret.room, default: HeldRoom()].holders += 1 }
  }

  /// Gives back one hold on the circuit of the room of `secret`; the last one closes it.
  public func release(secret: GroupCallSecret) {
    state.withLock { state in
      let room = state.held[secret.room]
      if let room, room.holders > 1 {
        state.held[secret.room]?.holders -= 1
        return
      }
      state.held[secret.room] = nil
      // Under the lock: a holder that comes now opens the port after it closed, not before
      for place in room?.opened.sorted() ?? [] {
        onion.release(Self.isolationKey(of: secret, place: place))
      }
    }
  }

  /// How many are in the room of `secret` now (`POST /gcall/peek`), on the route a join takes, in
  /// at most `peekBudget`: a request still open then is cancelled and the answer is unknown. One
  /// that `isPatient` has the time of a join, in which a new circuit can come up. Only a whole
  /// `{"n": k}` is a count: anything else is unknown, with its `Retry-After`, and says so when the
  /// mediator itself does not know the room.
  public func peek(secret: GroupCallSecret, viaTor: Bool, isPatient: Bool = false) async
    -> GroupCallPeek
  {
    hold(secret: secret)
    defer { release(secret: secret) }
    do {
      let reply = try await post(
        GroupCallControl.peekBody(secret: secret), path: ClearnetGroupCallJoin.peekPath,
        about: secret, viaTor: viaTor, failed: state.withLock { $0.failedPeeks },
        within: isPatient ? joinBudget : peekBudget)
      state.withLock { $0.failedPeeks = 0 }
      switch reply.status {
      case 200: return GroupCallPeek(count: GroupCallPeek.count(in: reply.body))
      case 404 where GroupCallPeek.isNotFound(reply.body):
        return GroupCallPeek(count: nil, notFound: true)
      default:
        return GroupCallPeek(count: nil, retryAfterMs: reply.retryAfter.map { Int64($0) * 1_000 })
      }
    } catch {
      log.debug("Group call peek not carried: \(errorTypeName(error))")
      if !Task.isCancelled, !Self.neverLeft(error) {
        state.withLock { state in
          state.failedPeeks += 1
          if isPatient { state.held[secret.room]?.lostRequests += 1 }
        }
      }
      return GroupCallPeek(count: nil)
    }
  }

  private func send(members: JSONObject, id: String, from ourDid: String) async throws
    -> ControlResult
  {
    if let mailboxControl {
      let mailbox: Bool
      do {
        mailbox = try await isMailbox(ourDid)
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        log.warning(
          "Group call not opened, the kind of its DID is unknown: \(errorTypeName(error))")
        return .notSent(.notConnected)
      }
      if mailbox {
        // An idle mailbox link is closed: the person waits on this open, so it is brought up
        guard await bringUpMailbox(ourDid) else { return .notSent(.notConnected) }
        return try await mailboxControl.request(
          whistleDid: ourDid, type: GroupCallControl.typeOpen, requires: [.gcall],
          members: members, id: id, timeout: AppConstants.Mediator.controlReplyTimeout
        ).result
      }
    }
    // A phone that just came back to the app is still connecting
    let isListed = try await withTimeoutOrNil(Self.sessionWait, clock: ContinuousClock()) {
      [client] in await client.observeConnection().first { $0?.lists(.gcall) == true } != nil
    }
    guard isListed == true else { return .notSent(.noSession) }
    // The mediator takes a request from the socket's own DID only; the group DID is in the members
    return try await client.request(
      GroupCallControl.typeOpen, requires: [.gcall], members: members, id: id)
  }
}

/// What a peek of a room found: how many are in it (0 for a room that is empty or gone), or nil
/// when that is unknown, and how long the server asked to wait before the next one. `notFound`
/// marks the unknown one of a room the mediator has no record of, which a gone room and
/// a lost record share.
public struct GroupCallPeek: Sendable, Equatable {
  public let count: Int?
  public let retryAfterMs: Int64?
  public let notFound: Bool

  public init(count: Int?, retryAfterMs: Int64? = nil, notFound: Bool = false) {
    self.count = count
    self.retryAfterMs = retryAfterMs
    self.notFound = notFound
  }

  /// Whether a 404 is the mediator's own word on the room, and not that of a proxy or of a server
  /// without the route.
  static func isNotFound(_ body: Data) -> Bool {
    let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any]
    return object?["error"] as? String == "not_found"
  }

  /// The count of a peek's answer, or nil for anything that is not `{"n": <count>}` with a
  /// non-negative count.
  static func count(in body: Data) -> Int? {
    guard let object = try? JSONSerialization.jsonObject(with: body) as? [String: Any],
      let n = object["n"] as? Int, n >= 0
    else { return nil }
    return n
  }
}
