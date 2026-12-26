import Foundation
import NyxCallProtocol
import NyxDomain
import NyxFoundation
import NyxNetwork
import NyxProtocol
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
}

/// The mediator side of a group call (`docs/protocols/group-calls.md`, "Mediator"): opening a room
/// with the pay-gated `gcall-open`, and the anonymous join that trades the call secret for a
/// LiveKit token and a relay-only TURN credential.
///
/// `gcall-open` goes from our group DID, on that DID's own socket (the mailbox's link when the DID
/// is a mailbox). The join is an HTTP request that carries a room, a join token and a random
/// participant id and nothing else, so the mediator learns of no account that joins.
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
  /// How many hold the circuit of each room: the call, each strip and ring that follows the room,
  /// and each peek in flight.
  private let holders = OSAllocatedUnfairLock<[String: Int]>(initialState: [:])
  private let log = NyxLog(.websocket)

  public init(
    client: MediatorControlClient, mailboxControl: (any WhistleControl)? = nil,
    isMailbox: @escaping @Sendable (String) async throws -> Bool = { _ in false },
    bringUpMailbox: @escaping @Sendable (String) async -> Bool = { _ in true },
    funding: (any PayFunding)? = nil, isPayEnforced: @escaping @Sendable () -> Bool = { true },
    clearnet: any GroupCallJoinRoute, onion: any GroupCallJoinRoute,
    newID: @escaping @Sendable () -> String = WireLimits.newID,
    peekBudget: Duration = .seconds(3)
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
  }

  /// How long an open waits for a connection that lists `gcall/1`.
  static let sessionWait: Duration = .seconds(10)

  /// True when the current connection lists `gcall/1`.
  public var isOffered: Bool { client.lists(.gcall) }

  /// Opens the room of `secret` for our group DID `ourDid`. A refusal for want of a `room` mark is
  /// paid for once, with a token of the wallet.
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

  /// Trades the secret for a grant. `viaTor` sends the request through the mediator's onion
  /// service: the levels that use Tor, and a mailbox's group.
  public func join(secret: GroupCallSecret, pid: String, viaTor: Bool) async -> GroupCallJoinResult
  {
    let body = GroupCallControl.joinBody(secret: secret, pid: pid)
    do {
      let reply = try await (viaTor ? onion : clearnet).post(
        body, isolation: Self.isolationKey(of: secret))
      switch reply.status {
      case 200:
        guard
          let grant = GroupCallJoinGrant.parse(body: String(decoding: reply.body, as: UTF8.self))
        else { return .unavailable }
        return .granted(grant)
      case 404: return .gone
      case 429: return .rateLimited
      default: return .unavailable
      }
    } catch is CancellationError {
      return .unavailable
    } catch {
      log.debug("Group call join not carried: \(errorTypeName(error))")
      return .unavailable
    }
  }

  /// The Tor circuit the join and the peeks of `secret`'s room share, and nothing else does.
  static func isolationKey(of secret: GroupCallSecret) -> String { "nyx-gcall-" + secret.room }

  /// Takes a hold on the circuit of the room of `secret`, given back with `release(secret:)`.
  public func hold(secret: GroupCallSecret) {
    holders.withLock { $0[Self.isolationKey(of: secret), default: 0] += 1 }
  }

  /// Gives back one hold on the circuit of the room of `secret`; the last one closes it.
  public func release(secret: GroupCallSecret) {
    let key = Self.isolationKey(of: secret)
    let last = holders.withLock { holders -> Bool in
      let left = (holders[key] ?? 0) - 1
      holders[key] = left > 0 ? left : nil
      return left <= 0
    }
    if last { onion.release(key) }
  }

  /// How many are in the room of `secret` now (`POST /gcall/peek`), on the route a join takes, in
  /// at most `peekBudget`: a request still open then is cancelled and the answer is unknown. Only
  /// a whole `{"n": k}` is a count: anything else is unknown, with its `Retry-After`, and says so when
  /// the mediator itself does not know the room.
  public func peek(secret: GroupCallSecret, viaTor: Bool) async -> GroupCallPeek {
    hold(secret: secret)
    defer { release(secret: secret) }
    return await withTaskGroup(of: GroupCallPeek?.self) { group in
      group.addTask { await self.ask(secret: secret, viaTor: viaTor) }
      group.addTask { [peekBudget] in
        try? await Task.sleep(for: peekBudget)
        return nil
      }
      let first = await group.next() ?? nil
      group.cancelAll()
      return first ?? GroupCallPeek(count: nil)
    }
  }

  private func ask(secret: GroupCallSecret, viaTor: Bool) async -> GroupCallPeek {
    do {
      let reply = try await (viaTor ? onion : clearnet).post(
        GroupCallControl.peekBody(secret: secret), path: ClearnetGroupCallJoin.peekPath,
        isolation: Self.isolationKey(of: secret))
      switch reply.status {
      case 200: return GroupCallPeek(count: GroupCallPeek.count(in: reply.body))
      case 404 where GroupCallPeek.isNotFound(reply.body):
        return GroupCallPeek(count: nil, notFound: true)
      default:
        return GroupCallPeek(count: nil, retryAfterMs: reply.retryAfter.map { Int64($0) * 1_000 })
      }
    } catch {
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

/// What a peek of a room found: how many are in it (0 for a room that is empty or gone), or nil when
/// that is unknown, and how long the server asked to wait before the next one. `notFound` marks the
/// unknown one of a room the mediator has no record of, which a gone room and a lost record share.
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
