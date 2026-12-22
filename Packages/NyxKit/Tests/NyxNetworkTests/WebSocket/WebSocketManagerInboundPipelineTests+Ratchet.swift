import Foundation
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxNetwork

/// The inbound pipeline with the ratchet layer (navia's `docs/protocol.md`):
/// nyx-android's `WebSocketManagerRatchetTest`. A peer frame that is neither in the ratchet nor one
/// of the bare types is ACKed and reaches no handler; a bare `init` reaches the handlers marked
/// bare; a ratchet frame reaches them as its inner message, marked ratchet, once the layer has
/// admitted it in the journal; a frame the layer settles without a handler is ACKed.
extension WebSocketManagerInboundPipelineTests {
  /// The ratchet layer as the pipeline sees it: what it was asked, and what it answers. A frame it
  /// admits goes into the fixture's journal under the inner message's id, as the real one does in
  /// its transaction.
  final class StubRatchet: RatchetReceiving {
    private struct State: Sendable {
      var frames: [RatchetFrame] = []
      var inner = RatchetWire.Inner(
        id: "inner-1", type: Inbound.typeChat, body: "{}", createdTime: nil)
      var drop: RatchetDropReason?
      var failure: (any Error)?
      var roots: [String: String] = [:]
      var admits = true
    }

    private let state = OSAllocatedUnfairLock(initialState: State())
    private let journal: FakeInboxJournal

    init(journal: FakeInboxJournal) { self.journal = journal }

    var frames: [RatchetFrame] { state.withLock { $0.frames } }

    func opens(_ inner: RatchetWire.Inner) { state.withLock { $0.inner = inner } }
    func drops(_ reason: RatchetDropReason) { state.withLock { $0.drop = reason } }
    func fails(_ error: any Error) { state.withLock { $0.failure = error } }
    func recovers() { state.withLock { $0.failure = nil } }
    func names(root: String, of device: String) { state.withLock { $0.roots[device] = root } }
    func refuses() { state.withLock { $0.admits = false } }

    func admits(_ frame: RatchetFrame) async throws -> Bool { state.withLock { $0.admits } }

    func rootOf(_ did: String) async throws -> String { state.withLock { $0.roots[did] ?? did } }

    func receive(
      _ frame: RatchetFrame, candidate: InboxRow,
      document: @Sendable (RatchetWire.Inner) -> String
    ) async throws -> RatchetReceiveOutcome {
      let (inner, drop, failure) = state.withLock {
        state -> (RatchetWire.Inner, RatchetDropReason?, (any Error)?) in
        state.frames.append(frame)
        return (state.inner, state.drop, state.failure)
      }
      if let failure { throw failure }
      if let drop { return .dropped(drop) }
      var row = candidate
      row.messageId = inner.id
      row.payload = document(inner)
      return .admitted(try await journal.admit(row))
    }
  }

  private static let ctBytes = Data("sealed".utf8)

  private func ratchetFrameMessage(_ id: String = "outer-1") -> UnpackedMessage {
    Inbound.message(
      id, type: RatchetWire.typeMsg, body: RatchetWire.outerBody(Self.ctBytes))
  }

  private func ratchetManager(_ ratchet: StubRatchet) -> (WebSocketManager, Timeline) {
    let manager = fixture.manager(ratchet: ratchet)
    let seen = Timeline()
    manager.addMessageHandler(id: Inbound.handlerID) { json in
      let document = try? JSONObject(parsing: json)
      seen.record(
        "\(document?.optString("id") ?? "?") \(document?.optString("type") ?? "?") "
          + "\(document?.optString(InboundChannel.fieldChannel) ?? "-")")
    }
    return (manager, seen)
  }

  @Test(
    "a peer frame that is neither in the ratchet nor a bare type is ACKed and reaches no handler")
  func bareFrameOutsideTheAllowListIsRefused() async throws {
    let ratchet = StubRatchet(journal: fixture.journal)
    let (manager, seen) = ratchetManager(ratchet)

    manager.onInboundFrame(Inbound.delivery("delivery-1", frame("f-1", Inbound.message("m-1"))))
    try await waitForIdle(manager)

    #expect(seen.events.isEmpty)
    #expect(ratchet.frames.isEmpty)
    #expect(fixture.journal.state(of: "m-1") == nil)
    #expect(ackedIDs == ["delivery-1"])
    #expect(manager.bareRefusedCount == 1)
  }

  @Test("a bare init reaches the handlers marked bare, with the outer created time")
  func bareInitReachesTheHandlers() async throws {
    let ratchet = StubRatchet(journal: fixture.journal)
    let (manager, seen) = ratchetManager(ratchet)

    manager.onInboundFrame(
      Inbound.delivery(
        "delivery-1", frame("f-1", Inbound.message("i-1", type: RatchetWire.typeInit))))
    try await waitForIdle(manager)

    #expect(seen.events == ["i-1 \(RatchetWire.typeInit) bare"])
    #expect(fixture.journal.state(of: "i-1") == .done)
    #expect(ackedIDs == ["delivery-1"])
  }

  @Test("a ratchet frame reaches the handlers as its inner message, marked ratchet")
  func ratchetFrameReachesTheHandlersAsItsInnerMessage() async throws {
    let ratchet = StubRatchet(journal: fixture.journal)
    ratchet.opens(
      RatchetWire.Inner(
        id: "inner-7", type: Inbound.typeChat, body: #"{"text":"hi"}"#, createdTime: nil))
    let (manager, seen) = ratchetManager(ratchet)

    manager.onInboundFrame(
      Inbound.delivery("delivery-1", frame("f-1", ratchetFrameMessage())))
    try await waitForIdle(manager)

    #expect(seen.events == ["inner-7 \(Inbound.typeChat) ratchet"])
    #expect(ratchet.frames.map(\.ct) == [Self.ctBytes])
    #expect(ratchet.frames.map(\.peerDid) == [Inbound.peerDID])
    // The journal row is the inner message's, never the outer frame's id
    #expect(fixture.journal.state(of: "inner-7") == .done)
    #expect(fixture.journal.state(of: "outer-1") == nil)
    #expect(ackedIDs == ["delivery-1"])
  }

  @Test(
    "a resend's sent_at reaches the handlers in the document, and a frame with none carries none")
  func sentAtReachesTheHandlers() async throws {
    let ratchet = StubRatchet(journal: fixture.journal)
    let documents = Timeline()
    let manager = fixture.manager(ratchet: ratchet)
    manager.addMessageHandler(id: Inbound.handlerID) { json in
      let document = try? JSONObject(parsing: json)
      documents.record(
        "\(document?.optString("id") ?? "?") "
          + "\(document?.optLong(InboundReceivedAt.fieldSentAt, fallback: -1) ?? -2)")
    }
    ratchet.opens(
      RatchetWire.Inner(
        id: "inner-1", type: Inbound.typeChat, body: "{}", createdTime: nil,
        sentAt: 1_700_000_000_000))
    manager.onInboundFrame(Inbound.delivery("delivery-1", frame("f-1", ratchetFrameMessage())))
    try await waitForIdle(manager)
    ratchet.opens(
      RatchetWire.Inner(id: "inner-2", type: Inbound.typeChat, body: "{}", createdTime: nil))
    manager.onInboundFrame(
      Inbound.delivery("delivery-2", frame("f-2", ratchetFrameMessage("outer-2"))))
    try await waitForIdle(manager)

    #expect(documents.events == ["inner-1 1700000000000", "inner-2 -1"])
  }

  @Test(
    "a frame of a device reaches the handlers from its root, to our root, with the device as via")
  func deviceFrameReachesTheHandlersUnderItsRoot() async throws {
    let device = "did:peer:2.EzPeerPhone"
    let ratchet = StubRatchet(journal: fixture.journal)
    ratchet.names(root: Inbound.peerDID, of: device)
    let documents = Timeline()
    let manager = fixture.manager(ratchet: ratchet)
    manager.addMessageHandler(id: Inbound.handlerID) { json in
      let document = try? JSONObject(parsing: json)
      documents.record(
        "\(document?.optString("from") ?? "?") \(document?.optString("via") ?? "-")")
    }

    manager.onInboundFrame(
      Inbound.delivery(
        "delivery-1",
        frame(
          "f-1",
          Inbound.message(
            "outer-1", type: RatchetWire.typeMsg, body: RatchetWire.outerBody(Self.ctBytes),
            from: device))))
    manager.onInboundFrame(
      Inbound.delivery("delivery-2", frame("f-2", ratchetFrameMessage("outer-2"))))
    try await waitForIdle(manager)

    #expect(documents.events == ["\(Inbound.peerDID) \(device)", "\(Inbound.peerDID) "])
  }

  @Test("a frame the layer does not admit is ACKed and never opened")
  func unadmittedFrameIsACKed() async throws {
    let ratchet = StubRatchet(journal: fixture.journal)
    ratchet.refuses()
    let (manager, seen) = ratchetManager(ratchet)

    manager.onInboundFrame(
      Inbound.delivery("delivery-1", frame("f-1", ratchetFrameMessage())))
    try await waitForIdle(manager)

    #expect(seen.events.isEmpty)
    #expect(ratchet.frames.isEmpty)
    #expect(ackedIDs == ["delivery-1"])
  }

  @Test("a ratchet frame the layer settles without a handler is ACKed and counted")
  func droppedFrameIsACKed() async throws {
    let ratchet = StubRatchet(journal: fixture.journal)
    ratchet.drops(.duplicate)
    let (manager, seen) = ratchetManager(ratchet)

    manager.onInboundFrame(
      Inbound.delivery("delivery-1", frame("f-1", ratchetFrameMessage())))
    try await waitForIdle(manager)

    #expect(seen.events.isEmpty)
    #expect(ackedIDs == ["delivery-1"])
    #expect(manager.ratchetDroppedCount == 1)
  }

  @Test("a failure inside the layer leaves the frame unACKed, and the redelivery opens it")
  func failureLeavesTheFrameForRedelivery() async throws {
    let ratchet = StubRatchet(journal: fixture.journal)
    ratchet.fails(TestFailure("database busy"))
    let (manager, seen) = ratchetManager(ratchet)

    manager.onInboundFrame(
      Inbound.delivery("delivery-1", frame("f-1", ratchetFrameMessage())))
    try await waitForIdle(manager)
    #expect(seen.events.isEmpty)
    #expect(ackPacks == 0)

    ratchet.recovers()
    manager.onInboundFrame(
      Inbound.delivery("delivery-1", frame("f-1", ratchetFrameMessage())))
    try await waitForIdle(manager)

    #expect(seen.events == ["inner-1 \(Inbound.typeChat) ratchet"])
    #expect(ackedIDs == ["delivery-1"])
  }
}
