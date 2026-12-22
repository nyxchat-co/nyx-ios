import Foundation
import NyxCallProtocol
import NyxDomain
import NyxNetwork
import NyxProtocol

/// What `CallInbox` hands a delivery to: the controller.
public protocol CallInboxTarget: Sendable {
  func offerReceived(peer: CallPeer, signal: CallSignal, ageMs: Int64) async
  func signalReceived(peer: CallPeer, signal: CallSignal) async
}

extension CallController: CallInboxTarget {
  public func offerReceived(peer: CallPeer, signal: CallSignal, ageMs: Int64) async {
    await handle(.offerReceived(peer: peer, signal: signal, ageMs: ageMs))
  }

  public func signalReceived(peer: CallPeer, signal: CallSignal) async {
    await handle(.signalReceived(peer: peer, signal: signal))
  }
}

/// A `gcall-ring` off the call lane (`docs/protocols/group-calls.md`, "Ring wake"): the call it
/// names, the member DID that sent it and our DID it went to, and how long it waited in the queue.
public struct GroupRingDelivery: Sendable, Equatable {
  public let groupId: String
  public let callId: String
  public let from: String
  public let to: String
  public let ageMs: Int64

  public init(groupId: String, callId: String, from: String, to: String, ageMs: Int64) {
    self.groupId = groupId
    self.callId = callId
    self.from = from
    self.to = to
    self.ageMs = ageMs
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
  private let refuse: @Sendable (CallPeer, CallSignal) async -> Void
  private let routing: (any CallDeviceRouting)?
  private let groupRing: @Sendable (GroupRingDelivery) async -> Void

  /// `inGroupCall` is true while a group call is in progress: a one-to-one offer meanwhile is
  /// answered `busy` through `refuse` and never rings.
  public init(
    resolver: any CallPeerResolver, target: any CallInboxTarget,
    inGroupCall: @escaping @Sendable () async -> Bool = { false },
    refuse: @escaping @Sendable (CallPeer, CallSignal) async -> Void = { _, _ in },
    routing: (any CallDeviceRouting)? = nil,
    groupRing: @escaping @Sendable (GroupRingDelivery) async -> Void = { _ in }
  ) {
    self.groupRing = groupRing
    self.routing = routing
    self.resolver = resolver
    self.target = target
    self.inGroupCall = inGroupCall
    self.refuse = refuse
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
          ageMs: delivery.ageMs))
      return
    }
    guard message.msgType.hasPrefix(CallConstants.typePrefix),
      let ourDid = message.to.first,
      let peer = await resolver.peer(from: message.from, to: ourDid),
      let signal = CallSignalCodec.decode(type: message.msgType, body: message.body)
    else { return }
    if let routing, await !routing.admit(signal, from: message.from, peer: peer) { return }
    switch signal.payload {
    case .offer:
      if await inGroupCall() {
        await refuse(peer, CallSignal(callId: signal.callId, seq: 1, payload: .end(.busy)))
        return
      }
      await target.offerReceived(peer: peer, signal: signal, ageMs: delivery.ageMs)
    default:
      await target.signalReceived(peer: peer, signal: signal)
    }
  }
}
