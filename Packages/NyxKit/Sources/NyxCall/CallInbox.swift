import Foundation
import NyxCallProtocol
import NyxDomain
import NyxNetwork
import NyxProtocol

/// What `CallInbox` hands a delivery to: the controller.
public protocol CallInboxTarget: Sendable {
  func offerReceived(
    peer: CallPeer, signal: CallSignal, ageMs: Int64, ringID: String?, inGroupCall: Bool
  ) async
  func signalReceived(peer: CallPeer, signal: CallSignal) async
  /// The frame of the ring `id` is read and brings no offer.
  func ringRead(id: String, missed: Bool) async
}

extension CallController: CallInboxTarget {
  public func offerReceived(
    peer: CallPeer, signal: CallSignal, ageMs: Int64, ringID: String?, inGroupCall: Bool
  ) async {
    await handle(
      .offerReceived(
        peer: peer, signal: signal, ageMs: ageMs, ringID: ringID, inGroupCall: inGroupCall))
  }

  public func signalReceived(peer: CallPeer, signal: CallSignal) async {
    await handle(.signalReceived(peer: peer, signal: signal))
  }

  public func ringRead(id: String, missed: Bool) async {
    await handle(.ringRead(id: id, missed: missed))
  }
}

/// A `gcall-ring` off the call lane (`docs/protocols/group-calls.md`, "Ring wake"): the call it
/// names, the member DID that sent it and our DID it went to, how long it waited in the queue, and
/// the id its wake names.
public struct GroupRingDelivery: Sendable, Equatable {
  public let groupId: String
  public let callId: String
  public let from: String
  public let to: String
  public let ageMs: Int64
  public let ringID: String?

  public init(
    groupId: String, callId: String, from: String, to: String, ageMs: Int64, ringID: String? = nil
  ) {
    self.groupId = groupId
    self.callId = callId
    self.from = from
    self.to = to
    self.ageMs = ageMs
    self.ringID = ringID
  }
}

/// The receiving side of the call lane (`docs/protocols/calls.md`, "The call protocol
/// `navia-call/1.0`"): a navia-call message is acted on only when Navia reported it authenticated
/// (the unpack does), its `from` is the peer of an `ACTIVE` `DIRECT` conversation that is not
/// blocked and `to[0]` is our DID in it, and the frame came off the call lane (the socket manager
/// routes only those here). A group call's ring off the main socket goes to `groupRing`. Anything
/// else is dropped, and nothing is sent back.
public struct CallInbox: Sendable {
  private let resolver: any CallPeerResolver
  private let target: any CallInboxTarget
  private let inGroupCall: @Sendable () async -> Bool
  private let routing: (any CallDeviceRouting)?
  private let groupRing: @Sendable (GroupRingDelivery) async -> Void
  private let firstWriteHeld: @Sendable (_ ourDid: String) async -> Bool

  /// `inGroupCall` is true while a group call is in progress: a one-to-one offer meanwhile never
  /// rings. A call to a DID of ours that `firstWriteHeld` neither rings nor is noted here: the main
  /// device takes it, and nothing of a call is written from that DID, yet or at this level.
  public init(
    resolver: any CallPeerResolver, target: any CallInboxTarget,
    firstWriteHeld: @escaping @Sendable (String) async -> Bool,
    inGroupCall: @escaping @Sendable () async -> Bool = { false },
    routing: (any CallDeviceRouting)? = nil,
    groupRing: @escaping @Sendable (GroupRingDelivery) async -> Void = { _ in }
  ) {
    self.groupRing = groupRing
    self.firstWriteHeld = firstWriteHeld
    self.routing = routing
    self.resolver = resolver
    self.target = target
    self.inGroupCall = inGroupCall
  }

  /// A ring's frame that was settled before it reached here.
  public func dropped(_ drop: CallLaneDrop) async {
    await unrung(drop.ringID, from: drop.from, to: drop.to)
  }

  /// A dropped offer never reaches the call, so its ring would run to the deadline: it ends now,
  /// with the missed-call notice, except a blocked contact's and one to a held DID, which stay
  /// quiet.
  private func unrung(_ ringID: String, from: String?, to: String?) async {
    var isQuiet = false
    if let from, let to { isQuiet = await resolver.isBlocked(from: from, to: to) }
    if let to, await firstWriteHeld(to) { isQuiet = true }
    await target.ringRead(id: ringID, missed: !isQuiet)
  }

  public func receive(_ delivery: CallLaneDelivery) async {
    let message = delivery.message
    if message.msgType == GroupCallRing.type {
      guard delivery.originDid == nil, let to = message.to.first,
        let body = GroupCallEndBody.decode(
          (try? JSONObject(parsing: message.body)).map(JSONValue.object))
      else { return }
      await groupRing(
        GroupRingDelivery(
          groupId: body.groupId, callId: body.callId, from: message.from, to: to,
          ageMs: delivery.ageMs, ringID: delivery.ringID))
      return
    }
    guard message.msgType.hasPrefix(CallConstants.typePrefix) else { return }
    // Before the device routing, which answers some signals from our DID
    if let to = message.to.first, await firstWriteHeld(to) {
      if message.msgType == CallSignal.Kind.offer.type, let ringID = delivery.ringID {
        await unrung(ringID, from: message.from, to: to)
      }
      return
    }
    guard let (peer, signal) = await admitted(message) else {
      if message.msgType == CallSignal.Kind.offer.type, let ringID = delivery.ringID {
        await unrung(ringID, from: message.from, to: message.to.first)
      }
      return
    }
    switch signal.payload {
    case .offer:
      await target.offerReceived(
        peer: peer, signal: signal, ageMs: delivery.ageMs, ringID: delivery.ringID,
        inGroupCall: await inGroupCall())
    default:
      await target.signalReceived(peer: peer, signal: signal)
    }
  }

  /// The chat and the signal of a call message, nil when it is dropped.
  private func admitted(_ message: UnpackedMessage) async -> (CallPeer, CallSignal)? {
    guard let ourDid = message.to.first,
      let peer = await resolver.peer(from: message.from, to: ourDid),
      let signal = CallSignalCodec.decode(type: message.msgType, body: message.body)
    else { return nil }
    if let routing, await !routing.admit(signal, from: message.from, peer: peer) { return nil }
    return (peer, signal)
  }
}
