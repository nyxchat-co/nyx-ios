import Foundation
import NyxDomain
import NyxTestSupport
import Testing

@testable import NyxAppCore
@testable import NyxCall

/// The hold an answered call takes through the app's own container, which the app lock waits for.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct AnsweredCallHoldTests {
  // The wait's end posts through the notification center, which a test process has none of
  @Test("an answered group ring holds too")
  func answeredGroupRing() async throws {
    let container = try ContainerHarness().container
    container.startCalls()
    let hold = container.answeredCallHold
    let system = UUID()

    await container.groupCallAnswer.waits(
      callId: "c", system: system, isWarned: true, atPin: true)
    #expect(await waitUntil { hold.isActive })
  }

  @Test("a call answered before the PIN holds from its Answer until it is over")
  func answeredBeforeThePin() async throws {
    let container = try ContainerHarness().container
    _ = container.singles.value("callKitSystem") {
      CallKitSystem(
        provider: QuietProvider(configuration: CallKitSystem.configuration()),
        controller: QuietCallController(), watchMayBePaired: { true })
    }
    container.startCalls()
    let hold = container.answeredCallHold

    #expect(await container.pushRang(uuid: UUID(), ageMs: nil, id: "3333333333333333"))
    #expect(!hold.isActive, "a ring that only sounds needs no keys")

    await container.callController.handle(.answerTapped)
    #expect(await waitUntil { hold.isActive })

    await container.callController.handle(.decline)
    #expect(await waitUntil { !hold.isActive })
  }
}
