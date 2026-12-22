import Foundation
import NyxDomain
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxNetwork

/// The call lane of a mailbox link: a `lane:"call"` delivery of a mailbox goes to the call layer
/// and is ACKed on that link, and a signal that crosses sockets is settled without a handler.
extension WebSocketManagerInboundPipelineTests {
  static let mailboxDID = "did:peer:2.EzMailboxCallDid"
  static let callType = "https://didcomm.org/navia-call/1.0/offer"

  /// A call-lane delivery frame around `payload`, as the mediator writes it.
  static func callDelivery(_ deliveryID: String, _ payload: String) -> String {
    #"{"delivery_id":"\#(deliveryID)","lane":"call","age_ms":42,"json":"\#(payload)"}"#
  }

  /// A manager whose call handler records what it is handed as `deliveryID@originDid|age`.
  func callManager() -> (WebSocketManager, Timeline) {
    fixture.navia.registerWhistleDids([Self.mailboxDID, Self.whistleDID])
    let manager = fixture.manager()
    let handed = Timeline()
    manager.setCallHandler { delivery in
      handed.record("\(delivery.deliveryID)@\(delivery.originDid ?? "main")|\(delivery.ageMs)")
    }
    return (manager, handed)
  }

  func callMessage(_ id: String, to: [String]) -> UnpackedMessage {
    UnpackedMessage(
      id: id, msgType: Self.callType, body: "{}", from: Inbound.peerDID, to: to,
      createdTime: 1_750_000_000, expiresTime: 1_750_086_400)
  }

  @Test(
    "a call-lane delivery of a mailbox link reaches the call handler once and is ACKed on that link"
  )
  func mailboxCallFrameReachesTheCallLayer() async throws {
    let (manager, handed) = callManager()
    let origin = FakeOrigin(whistleDid: Self.mailboxDID, isMailbox: true)
    let payload = frame("call-own", callMessage("c-own", to: [Self.mailboxDID]))

    #expect(manager.offer(Self.callDelivery("d-call", payload), origin: origin))
    try await waitForIdle(manager)

    #expect(handed.events == ["d-call@\(Self.mailboxDID)|42"])
    #expect(origin.acks == ["d-call"])
    #expect(ackPacks == 0)
  }

  /// What a call-lane frame that does not belong to its socket is settled as.
  struct CrossedCall: Sendable, CustomTestStringConvertible {
    let name: String
    let originIsMailbox: Bool
    let to: [String]
    var testDescription: String { name }
  }

  @Test(
    "a call-lane frame of the wrong kind of link, or for another DID, is ACKed on its link and handed to nobody",
    arguments: [
      CrossedCall(name: "whistle link", originIsMailbox: false, to: [Self.whistleDID]),
      CrossedCall(name: "mailbox link, other DID", originIsMailbox: true, to: [Self.whistleDID]),
      CrossedCall(
        name: "mailbox link, two DIDs", originIsMailbox: true,
        to: [Self.mailboxDID, Inbound.ownDID]),
    ])
  func crossedCallFrameIsSettled(_ crossed: CrossedCall) async throws {
    let (manager, handed) = callManager()
    let did = crossed.originIsMailbox ? Self.mailboxDID : Self.whistleDID
    let origin = FakeOrigin(whistleDid: did, isMailbox: crossed.originIsMailbox)
    let payload = frame("call-x", callMessage("c-x", to: crossed.to))

    #expect(manager.offer(Self.callDelivery("d-x", payload), origin: origin))
    try await waitForIdle(manager)

    #expect(handed.events.isEmpty)
    #expect(origin.acks == ["d-x"])
    #expect(ackPacks == 0)
  }

  @Test("a call signal for a mailbox DID on the main socket is ACKed there and handed to nobody")
  func mailboxSignalOnTheMainSocketIsSettled() async throws {
    fixture.packer.answer { call in
      .packed(call.openNavia ? ManagerFixture.packedAuth : Inbound.packedAck)
    }
    fixture.navia.registerWhistleDids([Self.mailboxDID])
    let manager = try await fixture.authenticatedManager()
    let handed = Timeline()
    manager.setCallHandler { delivery in handed.record(delivery.deliveryID) }
    let payload = frame("call-main", callMessage("c-main", to: [Self.mailboxDID]))
    let acksBefore = ackPacks

    manager.onInboundFrame(Self.callDelivery("d-main", payload))
    try await waitForIdle(manager)

    try #require(await waitUntil { ackPacks == acksBefore + 1 })
    #expect(ackedIDs.last == "d-main")
    #expect(handed.events.isEmpty)
    #expect(flowWarnings.contains("A call signal for a mailbox came on the main socket - settled"))
  }
}
