import NyxDomain
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxData

/// A control frame refused for want of a mark, with no token to pay for it, asks for the paywall
/// and leaves its recipient unpaid.
@Suite(.timeLimit(.minutes(1)))
struct NaviaControlWirePaymentTests {
  let navia = FakeMessageNavia()
  let socket = FakeWebSocketRepository(connected: true)
  let funding = FakePayFunding()

  private func send(onNeedsSubscription: @escaping @Sendable () -> Void) async throws
    -> WireResult
  {
    navia.answer { _ in "packed" }
    socket.stub {
      $0.sendRouted = { _ in
        throw MediatorNackedError(code: .paymentRequired, retryAfterSeconds: nil)
      }
    }
    let wire = NaviaControlWire(
      navia: navia, webSocketRepository: socket, whistleWire: FakeWhistleWire(),
      payFunding: funding, onNeedsSubscription: onNeedsSubscription, log: NyxLog(.chat))
    return try await wire.send(
      envelope: "{}", from: "did:peer:2.Ez6LSme", to: "did:peer:2.Ez6LSyou")
  }

  @Test("no token asks for the paywall and leaves the recipient unpaid")
  func noTokenAsksForPaywall() async throws {
    funding.script(.noToken)
    let asked = AskedCounter()

    let result = try await send { asked.bump() }

    #expect(result == .unpaid)
    #expect(asked.count == 1)
  }

  @Test(
    "funding out of reach holds the row, and a refusal after a token was paid counts as a try; neither asks for the paywall"
  )
  func otherFundingResultsStaySilent() async throws {
    let asked = AskedCounter()
    funding.script(.unavailable)
    #expect(try await send { asked.bump() } == .held)
    funding.script(.funded, .funded)
    #expect(try await send { asked.bump() } == .unconfirmed)

    #expect(asked.count == 0)
  }
}

private final class AskedCounter: Sendable {
  private let value = OSAllocatedUnfairLock(initialState: 0)
  var count: Int { value.withLock { $0 } }
  func bump() { value.withLock { $0 += 1 } }
}
