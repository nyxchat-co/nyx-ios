import NyxFoundation
import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// `ClearIncomingNotificationsUseCase` and `RequestNotificationPermissionUseCase`
/// (`docs/protocols/push.md`, "Registration"): clearing removes the notifications of the kinds
/// asked for only, and the system dialog is requested once per install, right after the PIN while
/// the level has push, and otherwise at the first transfer or the first call. Where the
/// permission needs no request nothing is requested and nothing is recorded. Ported from
/// nyx-android's `ClearIncomingNotificationsUseCaseTest` and
/// `RequestNotificationPermissionUseCaseTest`, whose private fakes are `NyxLogicTestSupport`'s
/// here.
@Suite(.timeLimit(.minutes(1)))
struct NotificationUseCaseTests {
  private let access = FakeNotificationAccessRepository()
  private let setting = FakePushAllowance()
  private let prompter = RecordingNotificationPermissionPrompter()

  private var requestNotificationPermission: RequestNotificationPermissionUseCase {
    RequestNotificationPermissionUseCase(
      accessRepository: access, pushAllowed: setting.read, prompter: prompter)
  }

  private func request(_ trigger: RequestNotificationPermissionUseCase.Trigger) async throws
    -> RequestNotificationPermissionUseCase.Result
  {
    try await requestNotificationPermission(.init(trigger: trigger))
  }

  // MARK: ClearIncomingNotificationsUseCase

  @Test("should take the notifications of the given kinds out of the shade")
  func clearsTheKindsAskedFor() {
    let clearer = RecordingIncomingNotificationsClearer()

    ClearIncomingNotificationsUseCase(clearer: clearer)([.whistle])

    #expect(clearer.cleared == [[.whistle]])
    #expect(clearer.alertsForgotten == 0)
  }

  // MARK: RequestNotificationPermissionUseCase

  @Test("should ask when Home shows where the level has push")
  func asksAtThePin() async throws {
    let result = try await request(.home)

    #expect(result == .requested)
    #expect(prompter.requests == 1)
    #expect(access.requested)
  }

  @Test("should ask only once")
  func asksOnce() async throws {
    _ = try await request(.home)

    // When - the next PIN, the first transfer and the first call
    var results: [RequestNotificationPermissionUseCase.Result] = []
    for trigger in [RequestNotificationPermissionUseCase.Trigger.home, .firstTransfer, .firstCall] {
      results.append(try await request(trigger))
    }

    #expect(results == [.alreadyRequested, .alreadyRequested, .alreadyRequested])
    #expect(prompter.requests == 1)
  }

  @Test("should not ask at Home at a level without push")
  func notAtThePinWithoutPush() async throws {
    setting.allowed = false

    let result = try await request(.home)

    // Nothing is recorded, so the first transfer or call still asks
    #expect(result == .pushOff)
    #expect(prompter.requests == 0)
    #expect(!access.requested)
  }

  @Test("should ask at the first transfer when Home did not")
  func asksAtTheFirstTransfer() async throws {
    setting.allowed = false
    _ = try await request(.home)

    let result = try await request(.firstTransfer)

    #expect(result == .requested)
    #expect(prompter.requests == 1)
  }

  @Test("should ask at the first call when Home did not")
  func asksAtTheFirstCall() async throws {
    setting.allowed = false
    _ = try await request(.home)

    let result = try await request(.firstCall)

    #expect(result == .requested)
    #expect(prompter.requests == 1)
  }

  @Test("should not ask where the permission needs no request")
  func notWhereNotNeeded() async throws {
    // Given - the user already decided
    access.requestNeeded = false

    var results: [RequestNotificationPermissionUseCase.Result] = []
    for trigger in RequestNotificationPermissionUseCase.Trigger.allCases {
      results.append(try await request(trigger))
    }

    // Then - and records nothing
    #expect(results == [.notNeeded, .notNeeded, .notNeeded, .notNeeded])
    #expect(prompter.requests == 0)
    #expect(!access.requested)
  }

  @Test("should record the request before it shows the dialog")
  func recordsBeforeTheDialog() async throws {
    let recordedAtTheDialog = StateValue<Bool?>(nil)
    let access = access
    prompter.onRequest { recordedAtTheDialog.value = access.requested }

    _ = try await request(.home)

    #expect(recordedAtTheDialog.value == true, "the dialog came before the record")
    #expect(prompter.requests == 1)
  }

  // MARK: Not on Android

  @Test("should let a failed read of the request record through, as Android's use case does")
  func failedReadThrows() async {
    access.stub { $0.wasPermissionRequested = { throw TestFailure("store unreadable") } }

    await #expect(throws: TestFailure("store unreadable")) { try await request(.home) }
    #expect(prompter.requests == 0)
  }
}
