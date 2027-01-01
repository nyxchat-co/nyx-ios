import Foundation
import NyxCallProtocol
import NyxDomain
import NyxFoundation
import NyxNetwork
import NyxProtocol
import os

/// `CallSignaling` over the mediator's control plane (`docs/protocols/calls.md`, "Mediator control
/// plane").
///
/// A signal is packed as an inner message from our pairwise DID to the peer's, a direct authcrypt
/// frame with no forward (Navia 2.x has no `packNoForward`; `packDirect` between two pairwise DIDs
/// is the same inner step), and goes to the mediator in a `call-relay` that names `next` and the
/// ring token (`auth`) the two DIDs share, and no sender. The relay's id is minted once per signal:
/// a resend after a lost answer or a stale session carries the same id, so the mediator's replay
/// cache answers `replayed`, which is success.
public final class MediatorCallSignaling: CallSignaling, CallDeviceRouting {
  /// The `seq` of an `end` the caller sends to the devices that lost the answer: past any signal
  /// the call used.
  private static let elsewhereSeq: Int64 = 1_000_000
  /// How long a signal waits for another connection before it goes out again on the same one, and
  /// the pause before every such resend.
  private static let newConnectionWait: Duration = .seconds(10)
  private static let resendPause: Duration = .milliseconds(250)

  /// How many calls whose offer never went are remembered.
  private static let withheldKept = 16

  private let routes = CallRoutes()

  /// The device of the peer whose offer the call `callId` arrived with, nil for one we placed.
  public func callingDevice(_ callId: String) -> String? {
    if case .incoming(let device)? = routes.route(callId) { device } else { nil }
  }
  /// The calls whose offer was given up before anything of it was written, newest last: the contact
  /// never heard of them, and no `end` goes for one.
  private let withheld = OSAllocatedUnfairLock(initialState: [String]())
  private let devices: (any CallDevices)?
  private let client: MediatorControlClient
  /// Whether nothing is to be written from a DID of ours yet (`FirstWriteWait`): no signal of a
  /// call and no TURN request leaves from it then.
  private let firstWriteHeld: @Sendable (_ ourDid: String) async -> Bool
  /// Whether the contact can know this device, asked before an offer leaves (`Introductions`).
  private let introduced: @Sendable (CallPeer) async -> Bool
  private let isMailbox: @Sendable (String) async throws -> Bool
  private let mailboxControl: (any WhistleControl)?
  private let mailboxPacker: (any MailboxPeerPacking)?
  private let bringUpMailbox: @Sendable (String) async -> Bool
  private let packer: any MediatorFramePacking
  private let ringAuthority: any CallRingAuthority
  private let funding: (any PayFunding)?
  private let isPayEnforced: @Sendable () -> Bool
  private let clock: any Clock<Duration>
  private let newID: @Sendable () -> String
  private let log = NyxLog(.websocket)

  /// `funding` pays for the `ring` mark of a callee that has none (`payment_required`); without
  /// it the ring fails as a call that needs a subscription. Where payments are enforced the
  /// caller's own DID gets an `in` mark before an offer, so the callee's answers reach it. A signal
  /// from a mailbox DID is packed by `mailboxPacker` and sent on `mailboxControl` once
  /// `bringUpMailbox` has the link up: an idle mailbox link is closed.
  public init(
    client: MediatorControlClient, packer: any MediatorFramePacking,
    ringAuthority: any CallRingAuthority,
    firstWriteHeld: @escaping @Sendable (String) async -> Bool,
    introduced: @escaping @Sendable (CallPeer) async -> Bool,
    funding: (any PayFunding)? = nil,
    isPayEnforced: @escaping @Sendable () -> Bool = { true },
    isMailbox: @escaping @Sendable (String) async throws -> Bool = { _ in false },
    mailboxControl: (any WhistleControl)? = nil,
    mailboxPacker: (any MailboxPeerPacking)? = nil,
    bringUpMailbox: @escaping @Sendable (String) async -> Bool = { _ in true },
    devices: (any CallDevices)? = nil,
    clock: any Clock<Duration> = ContinuousClock(),
    newID: @escaping @Sendable () -> String = WireLimits.newID
  ) {
    self.devices = devices
    self.client = client
    self.firstWriteHeld = firstWriteHeld
    self.introduced = introduced
    self.isMailbox = isMailbox
    self.mailboxControl = mailboxControl
    self.mailboxPacker = mailboxPacker
    self.bringUpMailbox = bringUpMailbox
    self.packer = packer
    self.ringAuthority = ringAuthority
    self.funding = funding
    self.isPayEnforced = isPayEnforced
    self.clock = clock
    self.newID = newID
  }

  /// True when the current connection lists `call/2` and `ice-servers/1`: the call button's
  /// condition (`docs/protocols/calls.md`, "Mediator control plane").
  public var isOffered: Bool { client.lists(.call) && client.lists(.iceServers) }

  /// One relay per device the signal goes to: every device of the peer that is ringing, then the
  /// one that answered (`CallRoutes`). Without a device directory, or for a contact with one
  /// device, that is the one relay of a single-device call. A signal that waits for a connection
  /// waits as long as the call itself waits to reconnect.
  public func relay(_ signal: CallSignal, to peer: CallPeer) async -> CallRelayResult {
    // A linked device offers a call only to a contact that can know it: to any other nothing is
    // relayed, so nothing rings for a call that would be dropped
    if signal.kind == .offer, !(await mayOffer(peer)) {
      withheld.withLock { calls in
        calls.append(signal.callId)
        calls.removeFirst(max(calls.count - Self.withheldKept, 0))
      }
      return .failed(.unavailable, mayBeQueued: false)
    }
    if signal.kind == .end,
      withheld.withLock({ $0.contains { $0.utf8.elementsEqual(signal.callId.utf8) } })
    {
      return .acked
    }
    // Asked again here: the level may have been raised since the call had its peer
    if let devices, !(await devices.mayCall(from: peer.wireDid)) {
      return .failed(.unavailable, mayBeQueued: false)
    }
    guard signal.waitsForConnection else { return await relayToDevices(signal, peer: peer) }
    let result = try? await withTimeoutOrNil(
      .milliseconds(CallConstants.giveUpReconnectingMs), clock: clock
    ) { await self.relayToDevices(signal, peer: peer) }
    return result ?? .failed(.unavailable, mayBeQueued: true)
  }

  /// Whether an offer may leave for `peer`: its contact can know this device, and the call was not
  /// hung up while that was waited for.
  private func mayOffer(_ peer: CallPeer) async -> Bool {
    if Task.isCancelled { return false }
    let known = await introduced(peer)
    return known && !Task.isCancelled
  }

  private func relayToDevices(_ signal: CallSignal, peer: CallPeer) async -> CallRelayResult {
    guard let devices else { return await relayOne(signal, to: peer) }
    let ours = peer.wireDid
    let fallback = await devices.peerDids(peer.peerDid)
    if signal.kind == .offer { routes.setOutgoing(signal.callId, devices: fallback) }
    let targets = routes.targets(signal.callId, fallback: fallback)
    return await relay(signal, ours: ours, targets: targets, peer: peer)
  }

  private func relay(
    _ signal: CallSignal, ours: String, targets: [String], peer: CallPeer
  ) async -> CallRelayResult {
    let results = await withTaskGroup(of: CallRelayResult.self) { group in
      for target in targets {
        group.addTask {
          await self.relayOne(
            signal,
            to: CallPeer(
              conversationID: peer.conversationID, ourDid: ours, peerDid: target,
              displayName: peer.displayName, picture: peer.picture, isHidden: peer.isHidden))
        }
      }
      var all: [CallRelayResult] = []
      for await result in group { all.append(result) }
      return all
    }
    if results.contains(.acked) || results.isEmpty { return .acked }
    let queued = results.contains { if case .failed(_, true) = $0 { true } else { false } }
    guard case .failed(let failure, _)? = results.first else { return .acked }
    return .failed(failure, mayBeQueued: queued)
  }

  public func admit(_ signal: CallSignal, from device: String, peer: CallPeer) async -> Bool {
    switch signal.payload {
    case .offer:
      routes.setIncoming(signal.callId, device: device)
      return true
    case .answer:
      switch routes.answered(signal.callId, by: device) {
      case .first(let others):
        await tellElsewhere(signal.callId, devices: others, peer: peer)
        return true
      case .again: return true
      case .late: return false
      }
    case .end(let reason):
      switch routes.ending(signal.callId, from: device, reason: reason) {
      case .pass(let others):
        await tellElsewhere(signal.callId, devices: others, peer: peer)
        return true
      case .drop: return false
      }
    default:
      return routes.heard(signal.callId, from: device)
    }
  }

  /// `end {elsewhere}` to the devices of the peer that did not take the call: they stop ringing
  /// and log no missed call.
  private func tellElsewhere(_ callId: String, devices others: [String], peer: CallPeer) async {
    guard !others.isEmpty, devices != nil else { return }
    let ours = peer.wireDid
    let end = CallSignal(callId: callId, seq: Self.elsewhereSeq, payload: .end(.elsewhere))
    _ = await relay(end, ours: ours, targets: others, peer: peer)
  }

  private func relayOne(_ signal: CallSignal, to peer: CallPeer) async -> CallRelayResult {
    // Before the pack and the pay mark, and not left to `send`, which a signal that waits retries
    if await firstWriteHeld(peer.ourDid) { return .failed(.unavailable, mayBeQueued: false) }
    guard let jwe = await packInner(signal, peer: peer) else {
      return .failed(.notSupported, mayBeQueued: false)
    }
    guard let token = await ringToken(for: peer) else {
      return .failed(.notSupported, mayBeQueued: false)
    }
    let wake: CallRelay.Wake? =
      switch signal.kind {
      case .offer: .ring
      case .end where routes.cancels(signal.callId, device: peer.peerDid): .cancel
      default: nil
      }
    guard
      let members = CallRelay.members(
        kind: signal.kind, next: peer.peerDid, token: token, jwe: jwe, wake: wake)
    else { return .failed(.mediaFailed, mayBeQueued: false) }

    // The answer and the ice of the callee come back to us as call relays, which the mediator takes
    // only for a marked DID. The mark is put on whether payments are enforced or not, so that apps
    // hold it before the enforce word arrives; one already held costs nothing. Only where payments
    // are enforced does a mark that cannot be put on hold the ring back. The marks go on the socket
    // that carries the ring: no lookup knows the DID of a linked device, ours or the peer's.
    let socket = await markSocket(of: peer.ourDid)
    if signal.kind == .offer, let funding {
      switch await funding.fundIfMissing([PayMark(did: peer.ourDid, kind: .in)], on: socket) {
      case .funded: break
      case .noToken:
        if isPayEnforced() { return .failed(.needsSubscription, mayBeQueued: false) }
      case .unavailable:
        if isPayEnforced() { return .failed(.unavailable, mayBeQueued: false) }
      }
    }

    var relayID = newID()
    var attempts = 0
    var unknown = false
    var paid = false
    while true {
      attempts += 1
      let connection = client.connection
      let result: ControlResult
      do {
        result = try await send(
          CallRelay.typeRelay, requires: [.call], members: members, id: relayID,
          from: peer.ourDid)
      } catch {
        return .failed(.unavailable, mayBeQueued: unknown)
      }
      switch result {
      case .acked, .replied:
        return .acked
      case .nacked(let code, _):
        switch code {
        case .replayed: return .acked
        case .staleSession: break
        case .paymentRequired where !paid && signal.kind == .offer:
          paid = true
          guard let funding else { return .failed(.needsSubscription, mayBeQueued: unknown) }
          switch await funding.fund(
            required: [PayMark(did: peer.peerDid, kind: .ring)], optional: [], on: socket)
          {
          case .funded:
            // The refused ring is not published and has no effect, but a new id keeps the replay
            // cache out of it
            relayID = newID()
            attempts -= 1
            continue
          case .noToken: return .failed(.needsSubscription, mayBeQueued: unknown)
          case .unavailable: return .failed(.unavailable, mayBeQueued: unknown)
          }
        default: return .failed(CallFailure.of(code), mayBeQueued: unknown)
        }
      case .notSent(.notConnected), .notSent(.noSession), .notSent(.connectionChanged),
        .notSent(.socketRefused):
        guard signal.waitsForConnection else {
          return .failed(.notSupported, mayBeQueued: unknown)
        }
      case .notSent:
        return .failed(.notSupported, mayBeQueued: unknown)
      case .timedOut, .connectionLost:
        unknown = true
      }
      do {
        if signal.waitsForConnection {
          try await waitToResend(after: connection, on: socket)
        } else if attempts == 2 {
          return .failed(.unavailable, mayBeQueued: unknown)
        }
      } catch {
        return .failed(.unavailable, mayBeQueued: unknown)
      }
    }
  }

  /// Waits until a signal that went out on `used`, or found no connection, may go again: for the
  /// next connection of the main socket, while a mailbox's link is brought up by the send itself.
  private func waitToResend(after used: MediatorConnection?, on socket: MarkSocket) async throws {
    if socket == .main {
      let usedID = used?.session == nil ? nil : used?.id
      _ = try await withTimeoutOrNil(Self.newConnectionWait, clock: clock) {
        [client] () async throws -> Void in
        for await connection in client.observeConnection() {
          if let connection, connection.session != nil, connection.id != usedID { return }
        }
      }
    }
    try await clock.sleep(for: Self.resendPause)
  }

  /// Rings a member's DID for a group call (`docs/protocols/group-calls.md`, "Ring wake"): a
  /// `gcall-ring` from our group DID in a `call-relay` with `wake: ring` and the token of the
  /// member's ring key, for `ttlS`, what is left of the ring's 45 s. A DID that takes no group
  /// ring, or whose key changed since, answers `not_callable`;
  /// `payment_required` funds its `ring` mark and sends once more. One attempt otherwise, since the
  /// start's own wake still reaches the member. A mailbox DID never rings: its main socket must not
  /// speak for it. The ring goes from the DID this device speaks as, as the start did, so the
  /// member matches the two.
  ///
  /// - Returns: whether the mediator took the ring, or may have: an answer can be lost on its way.
  public func ringGroup(_ ring: GroupStartRinger.Ring, ttlS: Int64) async -> Bool {
    guard let members = await groupRelay(.ring, ring, ttlS: ttlS) else { return false }
    var staleRetried = false
    var paid = false
    while true {
      guard
        let result = try? await client.request(
          CallRelay.typeRelay, requires: [.call], members: members, id: newID())
      else { return false }
      switch result {
      case .acked, .replied, .nacked(.replayed, _), .timedOut, .connectionLost: return true
      case .nacked(.staleSession, _) where !staleRetried: staleRetried = true
      case .nacked(.paymentRequired, _) where !paid:
        paid = true
        guard case .funded? = await funding?.fund([PayMark(did: ring.member, kind: .ring)]) else {
          return false
        }
      default: return false
      }
    }
  }

  /// Ends `ring` on a phone that was woken and has not read it.
  ///
  /// - Returns: false when no connection took it or no answer came, so it is worth another attempt.
  public func cancelGroupRing(_ ring: GroupStartRinger.Ring) async -> Bool {
    guard
      let members = await groupRelay(.cancel, ring, ttlS: GroupCallRing.cancelTtlSeconds)
    else { return true }
    switch try? await client.request(
      CallRelay.typeRelay, requires: [.call], members: members, id: newID())
    {
    case .timedOut, .connectionLost, .nacked(.staleSession, _), .notSent(.notConnected),
      .notSent(.noSession), .notSent(.connectionChanged), .notSent(.socketRefused):
      return false
    default: return true
    }
  }

  private func groupRelay(
    _ wake: CallRelay.Wake, _ ring: GroupStartRinger.Ring, ttlS: Int64
  ) async -> JSONObject? {
    var from: String? = ring.ourRoot
    if let devices { from = await devices.ourDid(ring.ourRoot) }
    if let devices, let from, !(await devices.mayCall(from: from)) { return nil }
    guard let from, (try? await isMailbox(from)) == false,
      let message = GroupCallRing.message(
        wake, groupId: ring.groupId, callId: ring.callId, from: from, to: ring.member),
      case .packed(let jwe)? = try? await packer.packDirect(
        message, from: from, to: ring.member, openNavia: false)
    else { return nil }
    return GroupCallRing.relayMembers(
      wake, next: ring.member, token: GroupCallRing.token(key: ring.key, did: ring.member),
      ttlS: ttlS, jwe: jwe)
  }

  public func requestIceServers(from ourDid: String?) async -> CallGrantResult {
    if let devices, let ourDid, !(await devices.mayCall(from: ourDid)) {
      return .refused(.unavailable)
    }
    let id = newID()
    let result: ControlResult
    do {
      result = try await send(
        CallRelay.typeIceServersRequest, requires: [.iceServers], members: JSONObject(), id: id,
        from: ourDid)
    } catch {
      return .refused(.unavailable)
    }
    switch result {
    case .replied(let type, let body):
      guard type == CallRelay.typeIceServers, let grant = IceServersGrant.parse(body: body) else {
        return .refused(.unavailable)
      }
      return .granted(grant)
    case .nacked(let code, _):
      return .refused(CallFailure.of(code))
    case .notSent:
      return .refused(.notSupported)
    case .acked, .timedOut, .connectionLost:
      return .refused(.unavailable)
    }
  }

  public func release(usernames: [String], from ourDid: String?) async {
    for username in usernames {
      _ = try? await send(
        CallRelay.typeIceServersRelease, requires: [.iceServers],
        members: CallRelay.releaseMembers(username: username), id: nil, from: ourDid)
    }
  }

  /// One control request, on the socket of the DID it is sent from: the mailbox's own link when
  /// that DID is a mailbox, the main socket for any other. `id` is kept across the resends of one
  /// signal on either, so the mediator's replay cache dedupes them. When the registry cannot say
  /// whether `ourDid` is a mailbox nothing is written: the main socket is never the answer to a
  /// DID that may belong to a mailbox.
  private func send(
    _ type: String, requires: Set<MediatorFeature>, members: JSONObject, id: String?,
    from ourDid: String?
  ) async throws -> ControlResult {
    if let ourDid, await firstWriteHeld(ourDid) { return .notSent(.notConnected) }
    if let ourDid, let mailboxControl {
      guard let mailbox = try await kind(of: ourDid) else { return .notSent(.notConnected) }
      if mailbox {
        guard await bringUpMailbox(ourDid) else { return .notSent(.notConnected) }
        return try await mailboxControl.request(
          whistleDid: ourDid, type: type, requires: requires, members: members, id: id,
          timeout: AppConstants.Mediator.controlReplyTimeout
        ).result
      }
    }
    return try await client.request(type, requires: requires, members: members, id: id)
  }

  /// The ring token of `peer`, or nil when Navia is closed or cannot derive it.
  private func ringToken(for peer: CallPeer) async -> Data? {
    do {
      return try await ringAuthority.ringToken(ownDid: peer.ourDid, peerDid: peer.peerDid)
    } catch {
      log.warning("Call ring token not derived: \(errorTypeName(error))")
      return nil
    }
  }

  private func markSocket(of ourDid: String) async -> MarkSocket {
    guard let mailbox = try? await kind(of: ourDid) else { return .unknown }
    return mailbox ? .mailbox(ourDid) : .main
  }

  /// Whether `ourDid` is a mailbox, or nil when the registry cannot say: a signal is then sent on
  /// no socket, since the main socket is never the answer to a DID that may belong to a mailbox.
  private func kind(of ourDid: String) async throws -> Bool? {
    do {
      return try await isMailbox(ourDid)
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      log.warning(
        "Nothing written for a call, the kind of its DID is unknown: \(errorTypeName(error))")
      return nil
    }
  }

  /// The JWE of the inner message, or nil when it could not be built or packed.
  private func packInner(_ signal: CallSignal, peer: CallPeer) async -> String? {
    guard let encoded = try? CallSignalCodec.encode(signal),
      let body = try? JSONObject(parsing: encoded.body)
    else { return nil }
    var message = JSONObject()
    message.put("id", newID())
    message.put("type", encoded.type)
    message.put("from", peer.ourDid)
    message.put("to", JSONArray([peer.peerDid]))
    message.put("body", body)
    guard let plaintext = message.serialized() else { return nil }
    do {
      guard let mailbox = try await kind(of: peer.ourDid) else { return nil }
      // The main socket's pack refuses a mailbox DID; its signals have a pack of their own
      let packed: MediatorPack
      if mailbox, let mailboxPacker {
        packed = try await mailboxPacker.packMailboxPeerDirect(
          plaintext, from: peer.ourDid, to: peer.peerDid)
      } else {
        packed = try await packer.packDirect(
          plaintext, from: peer.ourDid, to: peer.peerDid, openNavia: false)
      }
      switch packed {
      case .packed(let frame): return frame
      case .naviaClosed: return nil
      }
    } catch is CancellationError {
      return nil
    } catch {
      log.warning("Call signal not packed: \(errorTypeName(error))")
      return nil
    }
  }
}
