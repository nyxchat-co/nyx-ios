import Foundation
import NyxCallProtocol
import NyxDomain
import NyxNetwork
import Testing
import os

@testable import NyxCall

private let wakeID = "a0a1a2a3a4a5a6a7"
private let chat = CallPeer(
  conversationID: "c1", ourDid: "did:peer:2.ours", peerDid: "did:peer:2.theirs", displayName: "Ana")

/// What the inbox did with a delivery, in order.
private final class Lines: Sendable {
  private let lines = OSAllocatedUnfairLock(initialState: [String]())
  func add(_ line: String) { lines.withLock { $0.append(line) } }
  var all: [String] { lines.withLock { $0 } }
}

private struct Target: CallInboxTarget {
  let lines: Lines
  func offerReceived(
    peer: CallPeer, signal: CallSignal, ageMs: Int64, ringID: String?, inGroupCall: Bool
  ) async {
    lines.add("offer \(ringID ?? "-")")
  }
  func signalReceived(peer: CallPeer, signal: CallSignal) async { lines.add("signal") }
  func ringRead(id: String, missed: Bool) async {
    lines.add(missed ? "missed \(id)" : "read \(id)")
  }
}

private struct Resolver: CallPeerResolver {
  let known: Bool
  var blocked = false
  func peer(from peerDid: String, to ourDid: String) async -> CallPeer? { known ? chat : nil }
  func isBlocked(from peerDid: String, to ourDid: String) async -> Bool { blocked }
}

private struct Routing: CallDeviceRouting {
  let admits: Bool
  /// Told of every signal the routing is asked about, as it can answer one.
  var lines: Lines?
  func admit(_ signal: CallSignal, from device: String, peer: CallPeer) async -> Bool {
    lines?.add("routed")
    return admits
  }
}

struct CallInboxTests {
  struct Arrival: Sendable, CustomTestStringConvertible {
    let testDescription: String
    var payload = CallSignal.Payload.offer(rev: 1, media: [.audio], sdp: "v=0 offer")
    var known = true
    var blocked = false
    var admitted = true
    /// Nothing may be written from our DID yet.
    var held = false
    var ringID: String? = wakeID
    let lines: [String]
  }

  @Test(
    "an offer is handed over with its ring id, and one that is dropped closes that id",
    arguments: [
      Arrival(testDescription: "an offer", lines: ["offer a0a1a2a3a4a5a6a7"]),
      Arrival(
        testDescription: "no chat with its sender", known: false,
        lines: [
          "missed a0a1a2a3a4a5a6a7"
        ]),
      Arrival(
        testDescription: "a blocked sender", known: false, blocked: true,
        lines: [
          "read a0a1a2a3a4a5a6a7"
        ]),
      Arrival(
        testDescription: "a refused device", admitted: false,
        lines: [
          "missed a0a1a2a3a4a5a6a7"
        ]),
      Arrival(testDescription: "dropped, with no id", known: false, ringID: nil, lines: []),
      Arrival(
        testDescription: "no offer", payload: .end(.cancelled), known: false, lines: []),
      Arrival(
        testDescription: "a held DID", held: true, lines: ["read a0a1a2a3a4a5a6a7"]),
      Arrival(testDescription: "a held DID, no ring", held: true, ringID: nil, lines: []),
      Arrival(
        testDescription: "a held DID, no offer", payload: .end(.cancelled), held: true,
        lines: []),
    ])
  func offers(_ arrival: Arrival) async throws {
    let lines = Lines()
    let inbox = CallInbox(
      resolver: Resolver(known: arrival.known, blocked: arrival.blocked),
      target: Target(lines: lines),
      firstWriteHeld: { arrival.held && $0 == chat.ourDid },
      routing: Routing(admits: arrival.admitted, lines: arrival.held ? lines : nil))
    let signal = CallSignal(
      callId: "6f1c2a7e-3b9d-4c51-9a0e-1d2f3b4c5d6e", seq: 1, payload: arrival.payload)
    let encoded = try CallSignalCodec.encode(signal)

    await inbox.receive(
      CallLaneDelivery(
        deliveryID: "d1", ageMs: 100, ringID: arrival.ringID,
        message: UnpackedMessage(
          id: "m1", msgType: encoded.type, body: encoded.body, from: chat.peerDid,
          to: [chat.ourDid], createdTime: 0, expiresTime: 0)))

    #expect(lines.all == arrival.lines)
  }

  @Test(
    "a ring's frame settled on the way ends its ring as missed, except a blocked contact's and one to a held DID",
    arguments: [
      (nil, false, false), ("did:peer:2.theirs", false, false), ("did:peer:2.theirs", true, false),
      ("did:peer:2.theirs", false, true),
    ])
  func settledOnTheWay(from: String?, blocked: Bool, held: Bool) async {
    let lines = Lines()
    let inbox = CallInbox(
      resolver: Resolver(known: false, blocked: blocked), target: Target(lines: lines),
      firstWriteHeld: { _ in held }, routing: Routing(admits: true))

    await inbox.dropped(CallLaneDrop(ringID: wakeID, from: from, to: from.map { _ in chat.ourDid }))

    #expect(lines.all == [blocked || held ? "read \(wakeID)" : "missed \(wakeID)"])
  }
}
