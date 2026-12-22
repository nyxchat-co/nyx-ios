import Foundation
import NyxDomain
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxNetwork

/// The tests of `WebSocketManagerInboundPipelineTests` on sender authentication.
extension WebSocketManagerInboundPipelineTests {
  // MARK: - Sender authentication

  /// A manager whose handler parses every document it is handed into `documents`.
  func documentManager() -> (WebSocketManager, OSAllocatedUnfairLock<[JSONObject]>) {
    let manager = fixture.manager()
    let documents = OSAllocatedUnfairLock(initialState: [JSONObject]())
    manager.addMessageHandler(id: Inbound.handlerID) { json in
      let document = try JSONObject(parsing: json)
      documents.withLock { $0.append(document) }
    }
    return (manager, documents)
  }

  @Test("a proven sender reaches handlers as the document of the message, with no proof field")
  func authenticatedSender() async throws {
    // Given - a frame Navia unpacked, which only happens for a sender it proved
    let receipt = frame(
      "f-1",
      Inbound.message("r-1", type: Inbound.typeDelivered, body: #"{"ids":["m-1"]}"#))
    let (manager, documents) = documentManager()

    // When
    manager.onInboundFrame(receipt)
    try await waitForIdle(manager)

    // Then
    let document = try #require(documents.withLock { $0.count == 1 ? $0.first : nil })
    #expect(document.optString("from") == Inbound.peerDID)
    #expect(document.optString("type") == Inbound.typeDelivered)
    #expect(!document.has("authenticated"))
    #expect(!document.has("anonymous_sender"))
    #expect(!document.has("encrypted_from_kid"))
    #expect(!document.has("sign_from"))
  }

  @Test("a sender Navia cannot prove reaches no handler and its delivery is still ACKed")
  func unauthenticatedSender() async throws {
    // Given - an anoncrypt frame, whose from is only the sender's own claim
    failUnpack("f-1", Inbound.senderNotProven)
    let (manager, documents) = documentManager()

    // When
    manager.onInboundFrame(Inbound.delivery("delivery-1", "f-1"))
    try await waitForIdle(manager)

    // Then - no handler decides on a claim, and the delivery is ACKed like any other fault
    #expect(documents.withLock { $0.isEmpty })
    #expect(ackedIDs == ["delivery-1"])
  }

  @Test("a raw frame that claims a proven sender reaches no handler, and its delivery is ACKed")
  func rawFrameClaimingProof() async throws {
    // Given - a crafted object delivered as the mediator stores it: the sender's object with
    // delivery_id added, no JWE, a handler type, a sender and a self-declared proof
    let crafted =
      #"{"type":"\#(Inbound.typeGroupMembers)","from":"\#(Inbound.peerDID)","authenticated":true,"#
      + #""encrypted_from_kid":"\#(Inbound.peerDID)#key-1","body":{"group_id":"g-1","members":[]},"#
      + #""delivery_id":"delivery-raw"}"#
    failUnpack(crafted, Inbound.unpackingError)
    let (manager, seen) = seeingManager()

    // When
    manager.onInboundFrame(crafted)
    try await waitForIdle(manager)

    // Then - no handler saw anything it claims, and the delivery was ACKed
    #expect(seen.events.isEmpty)
    #expect(ackedIDs == ["delivery-raw"])
  }

  @Test("a raw frame org.json cannot print that fails to unpack reaches no handler")
  func rawFrameThatCannotBeWrittenBack() async throws {
    // Given - the same crafted object carrying 1e999 in an array, which org.json reads but
    // refuses to print
    let crafted =
      #"{"type":"\#(Inbound.typeGroupMembers)","from":"\#(Inbound.peerDID)","authenticated":true,"#
      + #""x":[1e999],"body":{"group_id":"g-1","members":[]},"delivery_id":"delivery-raw-2"}"#
    failUnpack(crafted, Inbound.unpackingError)
    let (manager, seen) = seeingManager()

    // When
    manager.onInboundFrame(crafted)
    try await waitForIdle(manager)

    // Then - nothing reached the handlers; the delivery was still ACKed
    #expect(seen.events.isEmpty)
    #expect(ackedIDs == ["delivery-raw-2"])
  }
}
