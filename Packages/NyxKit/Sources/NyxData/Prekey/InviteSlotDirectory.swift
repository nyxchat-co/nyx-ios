import Foundation
import NyxDomain
import NyxFoundation
import NyxNetwork
import NyxProtocol

/// What an `InviteSlotDirectory` call came to.
public enum SlotResult<Value: Sendable>: Sendable {
  case ok(Value)

  /// The mediator holds no such slot: it was taken, dropped or expired, or never existed. All the
  /// same answer.
  case gone

  /// Over a limit; the same request may pass after `retryAfterSeconds`, when the mediator said.
  case rateLimited(retryAfterSeconds: Int64?)

  /// No retry will help when `permanent`: the mediator does not serve `slot/1` or refused the
  /// request. Otherwise the same request can be made again later.
  case failed(permanent: Bool)
}

extension SlotResult: Equatable where Value: Equatable {}

/// The mediator's one-time slots for word codes: the owner puts the sealed invite of a code for
/// the 24 hours of its life, the requester takes it once, and a refresh drops it. nyx-android's
/// `InviteSlotDirectory`.
public protocol InviteSlotDirectory: Sendable {
  /// Whether the main connection's session lists `slot/1`.
  func listed() -> Bool

  /// Stores `blob` under `id` for the code's life, from `did`. An `open` slot is read by anyone
  /// with `get`, as often as they ask, and is never taken; it lives `ttl` and not the code's life.
  func put(did: String, id: String, blob: String, open: Bool, ttl: Duration) async throws
    -> SlotResult<Void>

  /// Reads the blob of the open slot `id`, from our own DID `via`. A slot that is not open, or is
  /// gone, is `.gone`.
  func get(id: String, via: String) async throws -> SlotResult<String>

  /// Takes the blob of `id` with `claim`, from our own DID `via`. The same claim asks again after
  /// a lost answer and gets the blob again; any other claim gets `.gone`.
  func take(id: String, claim: Data, via: String) async throws -> SlotResult<String>

  /// Deletes `id` of `did`. A slot that is already gone counts as deleted.
  func drop(did: String, id: String) async throws -> SlotResult<Void>
}

/// `InviteSlotDirectory` over the control client, on a mailbox's own socket when the DID that asks
/// is a mailbox and on the main connection otherwise; it sends nothing on a connection whose
/// session lacks `slot/1`.
public struct MediatorInviteSlots: InviteSlotDirectory {
  private let controlClient: MediatorControlClient
  private let channel: any WhistleControl
  private let isMailbox: @Sendable (String) async -> Bool
  private let anonymityOn: @Sendable () -> Bool

  public init(
    controlClient: MediatorControlClient, channel: any WhistleControl,
    isMailbox: @escaping @Sendable (String) async -> Bool,
    anonymityOn: @escaping @Sendable () -> Bool = { false }
  ) {
    self.controlClient = controlClient
    self.channel = channel
    self.isMailbox = isMailbox
    self.anonymityOn = anonymityOn
  }

  public func listed() -> Bool { anonymityOn() || controlClient.lists(.slot) }

  public func put(did: String, id: String, blob: String, open: Bool, ttl: Duration) async throws
    -> SlotResult<Void>
  {
    guard
      let members = SlotExchange.putMembers(
        id: id, blob: blob, ttlSeconds: ttl.components.seconds, open: open)
    else { return .failed(permanent: true) }
    let result = try await attempt(from: did, SlotExchange.typePut, members)
    return read(result, goneIs: .failed(permanent: true)) {
      SlotExchange.isReply($0, for: id) ? () : nil
    }
  }

  public func take(id: String, claim: Data, via: String) async throws -> SlotResult<String> {
    guard let members = SlotExchange.takeMembers(id: id, claim: claim) else {
      return .failed(permanent: true)
    }
    let result = try await attempt(from: via, SlotExchange.typeTake, members)
    return read(result, goneIs: .gone) { SlotExchange.blob(of: $0, for: id) }
  }

  public func get(id: String, via: String) async throws -> SlotResult<String> {
    guard let members = SlotExchange.getMembers(id: id) else { return .failed(permanent: true) }
    let result = try await attempt(from: via, SlotExchange.typeGet, members)
    return read(result, goneIs: .gone) { SlotExchange.blob(of: $0, for: id) }
  }

  public func drop(did: String, id: String) async throws -> SlotResult<Void> {
    guard let members = SlotExchange.dropMembers(id: id) else { return .failed(permanent: true) }
    let result = try await attempt(from: did, SlotExchange.typeDrop, members)
    return read(result, goneIs: .ok(())) { SlotExchange.isReply($0, for: id) ? () : nil }
  }

  private func read<Value: Sendable>(
    _ result: ControlResult, goneIs: SlotResult<Value>, _ value: (String) -> Value?
  ) -> SlotResult<Value> {
    switch result {
    case .replied(let type, let body):
      if type == SlotExchange.typeSlot, let read = value(body) { return .ok(read) }
      return .failed(permanent: true)
    // A bare ACK is a mediator that does not serve the type
    case .acked:
      return .failed(permanent: true)
    case .nacked(let code, let retryAfter):
      switch code {
      case .gone: return goneIs
      case .rateLimited: return .rateLimited(retryAfterSeconds: retryAfter)
      default: return .failed(permanent: ![.unavailable, .staleSession, .replayed].contains(code))
      }
    case .notSent(let reason):
      return .failed(permanent: reason == .featureNotListed || reason == .noSession)
    case .timedOut, .connectionLost:
      return .failed(permanent: false)
    }
  }

  /// One request, asked again once with a fresh id and the same members (so the same claim) when
  /// no answer came. A lost connection is not asked again: the retry would find none.
  private func attempt(from did: String, _ type: String, _ members: JSONObject) async throws
    -> ControlResult
  {
    let first = try await send(from: did, type, members)
    return first == .timedOut ? try await send(from: did, type, members) : first
  }

  private func send(from did: String, _ type: String, _ members: JSONObject) async throws
    -> ControlResult
  {
    if await isMailbox(did) {
      return try await channel.request(
        whistleDid: did, type: type, requires: [.slot], members: members,
        timeout: AppConstants.Whistle.closeWaitForLink
      ).result
    }
    return try await controlClient.request(type, requires: [.slot], members: members)
  }
}
