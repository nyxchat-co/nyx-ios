import Testing

@testable import NyxDomain

@Suite(.timeLimit(.minutes(1)))
struct PaywallRequestsTests {
  @Test("a request reaches the one consumer, and none is kept for a late one")
  func requestsReachTheConsumer() async {
    let paywall = PaywallRequests()
    paywall.request(.contact)
    let requests = paywall.requests()

    paywall.request(.contact)
    paywall.request(.group)

    var received: [PaywallReason] = []
    for await reason in requests {
      received.append(reason)
      if received.count == 2 { break }
    }
    #expect(received == [.contact, .group])
  }

  @Test("the screen reads the reason once, and the Subscription row has none")
  func takeReadsOnce() {
    let paywall = PaywallRequests()
    paywall.setPending(.call)

    #expect(paywall.take() == .call)
    #expect(paywall.take() == .settings)
  }
}
