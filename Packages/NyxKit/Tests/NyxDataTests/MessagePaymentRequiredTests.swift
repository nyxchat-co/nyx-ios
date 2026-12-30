import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxData

/// What a send comes to when the mediator answers `payment_required` (`docs/protocols/pay.md`):
/// the marks are funded with a wallet token and the frame goes again once, and without a token a
/// message is parked with the notice of its chat, a control frame is left unpaid and a group frame
/// stays owed.
@Suite(.timeLimit(.minutes(1)))
struct MessagePaymentRequiredTests {
  static let directId = "direct-conversation-1"
  static let messageId = "message-uuid-1"
  static let ourDid = "did:key:zOurPairwise000000000"
  static let bobDid = "did:key:zBobPairwise000000000"
  static let envelope = #"{"id":"c-1","type":"t","body":{}}"#
  static let paymentRequired = MediatorNackedError(code: .paymentRequired, retryAfterSeconds: nil)

  let harness: MessageHarness

  init() async throws {
    harness = try MessageHarness()
    try await harness.db.insert(
      conversationRecord(
        id: Self.directId, name: "Bob",
        participants: [
          participant(Self.ourDid, "Alice", isCurrentUser: true),
          participant(Self.bobDid, "Bob", isCurrentUser: false),
        ]))
  }

  /// A mediator that refuses the first `refusals` writes.
  private func refuse(_ refusals: Int) {
    let left = OSAllocatedUnfairLock(initialState: refusals)
    harness.socket.stub {
      $0.sendRouted = { _ in
        let refused = left.withLock { left in
          defer { left = max(left - 1, 0) }
          return left > 0
        }
        if refused { throw Self.paymentRequired }
      }
    }
  }

  private func send() async throws -> Message {
    try await harness.repository.sendMessage(
      message(Self.messageId, in: Self.directId, from: Self.ourDid, content: "zdravo", at: 1_000))
  }

  private var controlWire: NaviaControlWire {
    NaviaControlWire(
      navia: harness.navia, webSocketRepository: harness.socket, whistleWire: harness.whistleWire,
      payFunding: harness.funding, log: NyxLog(.chat))
  }

  @Test("a message refused for want of a mark is funded for both DIDs and sent again once")
  func messageFundsThenResends() async throws {
    refuse(1)

    let result = try await send()

    #expect(result.status == .sent)
    #expect(harness.funding.asked.count == 1)
    #expect(
      Set(harness.funding.asked[0].map(\.did)) == [Self.bobDid, Self.ourDid])
  }

  @Test("a message refused again after funding is not funded a second time")
  func messageFundsOnce() async throws {
    refuse(2)

    let result = try await send()

    #expect(result.status == .failed)
    #expect(harness.funding.asked.count == 1)
  }

  @Test("a message with no token is parked, not failed, and its chat gets the notice")
  func messageWithoutTokenIsParked() async throws {
    refuse(1)
    harness.funding.script(.noToken)
    var seen = harness.notices.observe().makeAsyncIterator()
    #expect(await seen.next() == [])

    let result = try await send()

    #expect(result.status == .sending)
    #expect(await seen.next() == [Self.directId])
    #expect(try await harness.repository.getMessage(messageId: Self.messageId)?.status == .sending)
  }

  @Test("a parked message goes out when the contact writes, and the notice goes")
  func parkedMessageResends() async throws {
    refuse(1)
    harness.funding.script(.noToken)
    _ = try await send()

    harness.funding.script(.funded)
    await harness.repository.resendParked()

    #expect(try await harness.repository.getMessage(messageId: Self.messageId)?.status == .sent)
    #expect(harness.notices.parked().isEmpty)
  }

  @Test("a message that goes through takes the notice of its chat away")
  func sentClearsNotice() async throws {
    harness.notices.needsSubscription(conversationID: Self.directId)

    _ = try await send()

    var seen = harness.notices.observe().makeAsyncIterator()
    #expect(await seen.next() == [])
  }

  @Test("a control frame is funded and sent again once, and left unpaid when there is no token")
  func controlFrame() async throws {
    refuse(1)
    #expect(
      try await controlWire.send(envelope: Self.envelope, from: Self.ourDid, to: Self.bobDid)
        == .acked)

    refuse(1)
    harness.funding.script(.noToken)
    #expect(
      try await controlWire.send(envelope: Self.envelope, from: Self.ourDid, to: Self.bobDid)
        == .unpaid)
  }

  @Test("a frame refused after funding is not funded in a loop")
  func controlFrameFundsOnce() async throws {
    refuse(2)

    #expect(
      try await controlWire.send(envelope: Self.envelope, from: Self.ourDid, to: Self.bobDid)
        == .unconfirmed)
    #expect(harness.funding.asked.count == 1)
  }

  @Test("the marks of every unpaid copy of a group message are funded in one request")
  func groupCopiesFundTogether() async throws {
    refuse(2)
    let carolDid = "did:key:zCarolPairwise0000000"
    let frames = [Self.bobDid, carolDid].map {
      MessageRepositoryImpl.Copy(
        key: $0,
        frame: RoutedFrame(
          frame: "frame-\($0)", ackId: "ack-\($0)",
          payRequired: [PayMark(did: $0, kind: .in)],
          payOptional: [PayMark(did: Self.ourDid, kind: .in)]))
    }

    let wire = try await harness.repository.sendConfirmed(
      copies: frames, failureLog: "send failed",
      repack: { _ in
        RoutedFrame(frame: "again", ackId: "ack-again")
      })

    #expect(
      harness.funding.askedRequired == [
        [PayMark(did: Self.bobDid, kind: .in), PayMark(did: carolDid, kind: .in)]
      ])
    #expect(wire.acked.count == 2)
  }
}
