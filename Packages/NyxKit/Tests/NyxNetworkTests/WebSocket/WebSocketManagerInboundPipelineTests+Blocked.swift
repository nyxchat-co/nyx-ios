import Foundation
import NyxDomain
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxNetwork

extension WebSocketManagerInboundPipelineTests {
  @Test(
    "a blocked contact's message is opened, settled and ACKed, and only upkeep and chat-delete reach a handler",
    arguments: [
      (DIDCommType.basicMessage, Inbound.ownDID, false),
      (.basicMessage, Inbound.serverFacingDID, false),
      (.attachment, Inbound.ownDID, false), (.reaction, Inbound.ownDID, false),
      (.messageEdit, Inbound.ownDID, false), (.messageDelete, Inbound.ownDID, false),
      (.delivered, Inbound.ownDID, false), (.chatTimer, Inbound.ownDID, false),
      (.pin, Inbound.ownDID, false), (.groupInvite, Inbound.ownDID, false),
      (.contactConfirm, Inbound.ownDID, false), (.profile, Inbound.ownDID, false),
      (.groupInfo, Inbound.ownDID, false), (.chatDelete, Inbound.ownDID, true),
    ])
  func blockedContact(type: DIDCommType, to: String, reachesHandlers: Bool) async throws {
    let manager = fixture.manager(isBlockedPeer: { $0 == Inbound.peerDID })
    let events = Timeline()
    manager.addMessageHandler(id: Inbound.handlerID) { events.record(Self.idOf($0)) }
    let message = UnpackedMessage(
      id: "m-1", msgType: type.rawValue, body: "{}", from: Inbound.peerDID, to: [to],
      createdTime: 1_750_000_000, expiresTime: 1_750_086_400)

    manager.onInboundFrame(Inbound.delivery("delivery-1", frame("f-1", message)))
    try await waitForIdle(manager)

    #expect(events.events == (reachesHandlers ? ["m-1"] : []))
    #expect(fixture.journal.state(of: "m-1") == .done)
    #expect(ackedIDs == ["delivery-1"])
  }

  @Test("a block check that cannot be read handles nothing and acknowledges nothing")
  func unknownBlockFailsClosed() async throws {
    let manager = fixture.manager(isBlockedPeer: { _ in throw ChatsDamagedError() })
    let events = Timeline()
    manager.addMessageHandler(id: Inbound.handlerID) { events.record(Self.idOf($0)) }

    manager.onInboundFrame(Inbound.delivery("delivery-1", frame("f-1", Inbound.message("m-1"))))
    try await waitForIdle(manager)

    #expect(events.events.isEmpty)
    #expect(fixture.journal.state(of: "m-1") == .pending)
    #expect(fixture.journal.row(of: "m-1")?.attempts == 0)
    #expect(ackedIDs.isEmpty)
  }

  @Test("a block check that keeps failing for another reason ends after the normal attempts")
  func brokenBlockCheckEnds() async throws {
    let manager = fixture.manager(isBlockedPeer: { _ in throw TestFailure("store") })
    manager.addMessageHandler(id: Inbound.handlerID) { _ in }

    for _ in 0..<AppConstants.WebSocket.inboxMaxHandlerAttempts {
      manager.onInboundFrame(Inbound.delivery("delivery-1", frame("f-1", Inbound.message("m-1"))))
      try await waitForIdle(manager)
    }

    #expect(fixture.journal.state(of: "m-1") == .dead)
    #expect(ackedIDs == ["delivery-1"])
  }
}
