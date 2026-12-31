import Foundation
import NyxDomain
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxNetwork

/// The whistle links' share of `WebSocketManagerInboundPipelineTests`: the cross-socket wall (a
/// delivery for a whistle DID on the main socket, or for another DID on a link, is settled with no
/// handler), the ACK going to the socket the delivery came on, and the main connection's clock
/// staying out of the link's frames.
extension WebSocketManagerInboundPipelineTests {
  static let whistleDID = "did:peer:2.EzWhistleSourceDid"
  static let otherWhistleDID = "did:peer:2.EzOtherWhistleDid"

  /// A message from `peerDID` addressed to `to`.
  static func addressed(_ id: String, to: [String]) -> UnpackedMessage {
    UnpackedMessage(
      id: id, msgType: Inbound.typeChat, body: "{}", from: Inbound.peerDID, to: to,
      createdTime: 1_750_000_000, expiresTime: 1_750_086_400)
  }

  /// A whistle link's socket: it records the ACKs it was asked to send, and ends when told to.
  final class FakeOrigin: InboundOrigin {
    private struct State {
      var retired = false
      var acks: [String] = []
    }

    let whistleDid: String
    let isMailbox: Bool
    private let clockLead: Int64
    private let state = OSAllocatedUnfairLock(initialState: State())

    /// `clockLead` is how far this link has the device's clock ahead of the mediator's.
    init(whistleDid: String, isMailbox: Bool = false, clockLead: Int64 = 0) {
      self.whistleDid = whistleDid
      self.isMailbox = isMailbox
      self.clockLead = clockLead
    }

    var acks: [String] { state.withLock { $0.acks } }

    func retire() { state.withLock { $0.retired = true } }

    func isRetired() -> Bool { state.withLock { $0.retired } }

    func ack(target: String) { state.withLock { $0.acks.append(target) } }

    func onDeviceClock(_ receivedAt: Int64, now: Int64) -> Int64 { receivedAt + clockLead }
  }

  /// A manager whose Navia knows `whistleDID` and `otherWhistleDID` as whistle accounts.
  func whistleManager() -> (WebSocketManager, Timeline) {
    fixture.navia.registerWhistleDids([Self.whistleDID, Self.otherWhistleDID])
    return recordingManager()
  }

  // MARK: - A frame on its own link

  @Test("a link frame addressed to its own whistle DID is handled and ACKed on the link alone")
  func linkFrameForItsOwnDID() async throws {
    // Given
    let (manager, events) = whistleManager()
    let origin = FakeOrigin(whistleDid: Self.whistleDID)
    let payload = frame("link-own", Self.addressed("m-own", to: [Self.whistleDID]))

    // When
    #expect(manager.offer(Inbound.delivery("d-own", payload), origin: origin))
    try await waitForIdle(manager)

    // Then
    #expect(events.events == ["m-own"])
    #expect(origin.acks == ["d-own"])
    #expect(ackPacks == 0)
  }

  @Test("a link frame addressed to another DID is settled on the link with no handler")
  func linkFrameForAnotherDID() async throws {
    // Given - a frame for the main account, delivered on a whistle link
    let (manager, events) = whistleManager()
    let origin = FakeOrigin(whistleDid: Self.whistleDID)
    let payload = frame("link-main", Inbound.message("m-main"))

    // When
    #expect(manager.offer(Inbound.delivery("d-main", payload), origin: origin))
    try await waitForIdle(manager)

    // Then - ACKed like an unpackable frame, on the link, and handed to nobody
    #expect(events.events.isEmpty)
    #expect(origin.acks == ["d-main"])
    #expect(ackPacks == 0)
    #expect(flowWarnings.contains("A delivery crossed sockets - settled without a handler"))
  }

  @Test("a link frame addressed to another whistle DID is settled with no handler")
  func linkFrameForAnotherWhistleDID() async throws {
    let (manager, events) = whistleManager()
    let origin = FakeOrigin(whistleDid: Self.whistleDID)
    let payload = frame("link-other", Self.addressed("m-other", to: [Self.otherWhistleDID]))

    #expect(manager.offer(Inbound.delivery("d-other", payload), origin: origin))
    try await waitForIdle(manager)

    #expect(events.events.isEmpty)
    #expect(origin.acks == ["d-other"])
  }

  @Test("a link frame addressed to its DID and another one too is settled with no handler")
  func linkFrameForSeveralDIDs() async throws {
    let (manager, events) = whistleManager()
    let origin = FakeOrigin(whistleDid: Self.whistleDID)
    let payload = frame(
      "link-two", Self.addressed("m-two", to: [Self.whistleDID, Inbound.ownDID]))

    #expect(manager.offer(Inbound.delivery("d-two", payload), origin: origin))
    try await waitForIdle(manager)

    #expect(events.events.isEmpty)
    #expect(origin.acks == ["d-two"])
  }

  @Test("a link frame is dropped once its link has ended, handled or crossing")
  func linkFrameAfterRetire() async throws {
    // Given - a link that ended before the decode stage reached its frames
    let (manager, events) = whistleManager()
    let origin = FakeOrigin(whistleDid: Self.whistleDID)
    let own = frame("link-late", Self.addressed("m-late", to: [Self.whistleDID]))
    let crossing = frame("link-late-x", Inbound.message("m-late-x"))
    origin.retire()

    // When
    #expect(manager.offer(Inbound.delivery("d-late", own), origin: origin))
    #expect(manager.offer(Inbound.delivery("d-late-x", crossing), origin: origin))
    try await waitForIdle(manager)

    // Then
    #expect(events.events.isEmpty)
    #expect(origin.acks.isEmpty)
    #expect(ackPacks == 0)
  }

  @Test("a crossing link frame whose link ends while it unpacks is not ACKed")
  func linkEndsWhileCrossingFrameUnpacks() async throws {
    // Given
    let (manager, events) = whistleManager()
    let origin = FakeOrigin(whistleDid: Self.whistleDID)
    let gate = holdUnpack("link-held", Inbound.message("m-held"))
    #expect(manager.offer(Inbound.delivery("d-held", "link-held"), origin: origin))
    try await waitForUnpack("link-held")

    // When
    origin.retire()
    gate.open()
    try await waitForIdle(manager)

    // Then
    #expect(events.events.isEmpty)
    #expect(origin.acks.isEmpty)
  }

  @Test("a crossing link frame with no delivery id has nothing to ACK")
  func crossingLinkFrameWithoutDeliveryID() async throws {
    let (manager, events) = whistleManager()
    let origin = FakeOrigin(whistleDid: Self.whistleDID)
    let payload = frame("link-bare", Inbound.message("m-bare"))

    #expect(manager.offer(payload, origin: origin))
    try await waitForIdle(manager)

    #expect(events.events.isEmpty)
    #expect(origin.acks.isEmpty)
  }

  // MARK: - A frame on the main socket

  @Test("a main-socket frame addressed to a whistle DID is settled with no handler")
  func mainFrameForAWhistleDID() async throws {
    // Given - the mediator delivers a frame for a whistle account on the main socket
    let (manager, events) = whistleManager()
    let payload = frame("main-whistle", Self.addressed("m-w", to: [Self.whistleDID]))

    // When
    manager.onInboundFrame(Inbound.delivery("d-w", payload))
    try await waitForIdle(manager)

    // Then - ACKed by its delivery id on the main socket, as an unpackable frame is
    #expect(events.events.isEmpty)
    #expect(ackedIDs == ["d-w"])
    #expect(flowWarnings.contains("A delivery crossed sockets - settled without a handler"))
  }

  @Test("a main-socket frame that names a whistle DID among its recipients is settled too")
  func mainFrameWithAWhistleRecipient() async throws {
    let (manager, events) = whistleManager()
    let payload = frame(
      "main-two", Self.addressed("m-two", to: [Inbound.ownDID, Self.otherWhistleDID]))

    manager.onInboundFrame(Inbound.delivery("d-two", payload))
    try await waitForIdle(manager)

    #expect(events.events.isEmpty)
    #expect(ackedIDs == ["d-two"])
  }

  @Test(
    "what a frame calls for may be sent only on the mailbox it came on",
    arguments: [true, false])
  func handlersRunWithTheReachOfTheirFrame(onMailbox: Bool) async throws {
    let manager = fixture.manager()
    fixture.navia.registerWhistleDids([Self.whistleDID])
    let reaches = OSAllocatedUnfairLock(initialState: [String?]())
    manager.addMessageHandler(id: Inbound.handlerID) { _ in
      reaches.withLock { $0.append(MailboxReach.current.map { $0.mailbox ?? "none" }) }
    }

    if onMailbox {
      let origin = FakeOrigin(whistleDid: Self.whistleDID, isMailbox: true)
      let payload = frame("reach", Self.addressed("m-own", to: [Self.whistleDID]))
      #expect(manager.offer(Inbound.delivery("d-own", payload), origin: origin))
    } else {
      manager.onInboundFrame(Inbound.delivery("d-own", frame("reach", Inbound.message("m-own"))))
    }
    try await waitForIdle(manager)

    #expect(reaches.withLock { $0 } == [onMailbox ? Self.whistleDID : "none"])
  }

  @Test("a main-socket frame addressed to the main account is handled")
  func mainFrameForTheMainAccount() async throws {
    let (manager, events) = whistleManager()
    let payload = frame("main-own", Inbound.message("m-own"))

    manager.onInboundFrame(Inbound.delivery("d-own", payload))
    try await waitForIdle(manager)

    #expect(events.events == ["m-own"])
    #expect(ackedIDs == ["d-own"])
  }

  @Test("a crossing main-socket frame with no delivery id is neither handled nor ACKed")
  func crossingMainFrameWithoutDeliveryID() async throws {
    let (manager, events) = whistleManager()
    let payload = frame("main-bare", Self.addressed("m-bare", to: [Self.whistleDID]))

    manager.onInboundFrame(payload)
    try await waitForIdle(manager)

    #expect(events.events.isEmpty)
    #expect(ackPacks == 0)
  }

  @Test("a main-socket frame is left unsettled while Navia is closed")
  func mainFrameWhileNaviaClosedAfterUnpack() async throws {
    // Given - Navia unpacks the frame and is closed when its recipients are checked
    let (manager, events) = whistleManager()
    let payload = frame("main-closed", Self.addressed("m-closed", to: [Self.whistleDID]))
    fixture.navia.closeForWhistleVerdicts()

    // When
    manager.onInboundFrame(Inbound.delivery("d-closed", payload))
    try await waitForIdle(manager)

    // Then - nothing handled, counted or ACKed: the mediator redelivers
    #expect(events.events.isEmpty)
    #expect(ackPacks == 0)
  }

  @Test("a registry that cannot be read leaves the frame unsettled and the next one is handled")
  func unreadableRegistryLeavesTheFrame() async throws {
    // Given
    let (manager, events) = whistleManager()
    let first = frame("main-bad", Inbound.message("m-bad"))
    let second = frame("main-good", Inbound.message("m-good"))
    fixture.navia.failWhistleVerdicts(with: TestFailure("registry"))

    // When
    manager.onInboundFrame(Inbound.delivery("d-bad", first))
    try await waitForIdle(manager)
    fixture.navia.failWhistleVerdicts(with: nil)
    manager.onInboundFrame(Inbound.delivery("d-good", second))
    try await waitForIdle(manager)

    // Then
    #expect(events.events == ["m-good"])
    #expect(ackedIDs == ["d-good"])
  }

  // MARK: - The main connection's clock

  @Test("a link frame's received_at is moved by its own link's clock, not the main connection's")
  func linkFrameLeavesTheMainClockAlone() async throws {
    // Given - this device runs 2 minutes ahead of the mediator, as the main connection's upgrade
    // reply said
    let now = fixture.wallClock.currentTimeMillis
    fixture.navia.registerWhistleDids([Self.whistleDID])
    let (manager, seen) = seeingManager()
    manager.clockOffset(of: 0).seed(serverTime: now - 120_000, now: now)
    let origin = FakeOrigin(whistleDid: Self.whistleDID, clockLead: 5_000)
    let linkSentAt = now - 30_000
    let mainSentAt = now - 3 * 60 * 60 * 1_000

    // When - a link frame stamped 30 s ago arrives, then a main frame stamped three hours ago
    let linkPayload = frame("link-clock", Self.addressed("m-link", to: [Self.whistleDID]))
    #expect(
      manager.offer(
        Self.timedDelivery("d-link", linkPayload, receivedAt: linkSentAt), origin: origin))
    try await waitForIdle(manager)
    manager.onInboundFrame(
      Self.timedDelivery(
        "d-main", frame("main-clock", Inbound.message("m-main")), receivedAt: mainSentAt))
    try await waitForIdle(manager)

    // Then - the link frame was moved by the link's offset, and did not lower the main one
    let stamps = try seen.events.map { try JSONObject(parsing: $0).optLong("received_at") }
    #expect(stamps == [linkSentAt + 5_000, mainSentAt + 120_000])
  }
}
