import NyxDomain
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxData

/// A frame the mediator refuses for want of a mark is paid for once and written again.
@Suite struct SendPaidTests {
  enum End { case sent, paywall, refused }

  @Test(
    "a frame refused for payment goes again only once its marks are paid for",
    arguments: [
      (PayFundResult.funded, 1, 2, End.sent), (.funded, 2, 2, .refused),
      (.noToken, 1, 1, .paywall), (.unavailable, 1, 1, .refused),
    ])
  func pays(answer: PayFundResult, refusals: Int, writes: Int, end: End) async throws {
    let written = OSAllocatedUnfairLock(initialState: 0)
    let socket = FakeWebSocketRepository()
    socket.stub { stubs in
      stubs.sendRouted = { _ in
        let count = written.withLock {
          $0 += 1
          return $0
        }
        if count <= refusals {
          throw MediatorNackedError(code: .paymentRequired, retryAfterSeconds: nil)
        }
      }
    }
    let funding = FakePayFunding()
    funding.script(answer)
    let peer = PayMark(did: "did:test:peer", kind: .in)
    let own = PayMark(did: "did:test:own", kind: .in)
    let frame = RoutedFrame(frame: "{}", ackId: "a", payRequired: [peer], payOptional: [own])

    var ended = End.sent
    do {
      try await socket.sendPaid(frame, with: funding)
    } catch is PaymentRequiredError {
      ended = .paywall
    } catch is MediatorNackedError {
      ended = .refused
    }

    #expect(ended == end)
    #expect(written.withLock { $0 } == writes)
    #expect(funding.asked == [[peer, own]])
  }
}
