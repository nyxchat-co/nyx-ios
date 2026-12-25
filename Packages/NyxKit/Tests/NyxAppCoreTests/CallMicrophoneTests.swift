import NyxDesignSystem
import Testing

@testable import NyxAppCore

/// The microphone of a call: asked for before it starts, and while it runs when it was answered
/// outside the app.
@MainActor
struct CallMicrophoneTests {
  private final class FakePermission: MicrophonePermission {
    var isGranted = false
    /// What the user answers; iOS repeats a refusal without asking.
    var answer = true
    private(set) var requests = 0

    func request() async -> Bool {
      requests += 1
      isGranted = answer
      return answer
    }

    func openSettings() -> Bool { true }
  }

  @MainActor
  private final class Seen {
    var isActive = true
    var restarts = 0
    var refusals = 0
  }

  private let permission = FakePermission()
  private let seen = Seen()

  private func microphone() -> CallMicrophone {
    let microphone = CallMicrophone(
      permission: permission, isAppActive: { [seen] in seen.isActive },
      restartCapture: { [seen] in await MainActor.run { seen.restarts += 1 } })
    microphone.connect { [seen] in seen.refusals += 1 }
    return microphone
  }

  @Test(
    "a call waits for the answer to the question, and a refusal is said", arguments: [true, false])
  func asksBeforeTheCall(granted: Bool) async {
    permission.answer = granted

    #expect(await microphone().allows() == granted)

    #expect(permission.requests == 1)
    #expect(seen.refusals == (granted ? 0 : 1))
  }

  @Test("a call answered outside the app goes on, and is asked about once the app is active")
  func asksOnceTheAppIsActive() async {
    let microphone = microphone()
    seen.isActive = false
    #expect(await microphone.allows())
    #expect(permission.requests == 0)

    seen.isActive = true
    await microphone.check(callID: "c1")
    #expect(permission.requests == 1)
    #expect(seen.restarts == 1)

    // A call that starts with the grant is left alone
    await microphone.check(callID: "c2")
    #expect(seen.restarts == 1)
  }

  @Test("a call that runs without the microphone says so once")
  func saysOncePerCall() async {
    permission.answer = false
    let microphone = microphone()

    await microphone.check(callID: "c1")
    await microphone.check(callID: "c1")

    #expect(seen.refusals == 1)
    #expect(seen.restarts == 0)
  }
}
