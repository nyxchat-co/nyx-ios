import NyxFoundation
import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// The push registration's two use cases, the connection's and the logout's, and what the sync
/// hands back when its repository throws.
@Suite(.timeLimit(.minutes(1)))
struct PushRegistrationUseCaseTests {
  @Test("should bring the registration up to date on a connection, and remove it at logout")
  func syncsThenRemoves() async throws {
    let registration = FakePushRegistrationRepository()

    try await SyncPushRegistrationUseCase(repository: registration)()
    await RemovePushRegistrationUseCase(repository: registration)()

    #expect(registration.calls == [.syncOnConnection, .removeRegistration])
  }

  @Test("should let a failed sync through to its caller")
  func failedSyncThrows() async {
    let registration = FakePushRegistrationRepository()
    registration.stub { $0.syncOnConnection = { throw TestFailure("store unreadable") } }

    await #expect(throws: TestFailure("store unreadable")) {
      try await SyncPushRegistrationUseCase(repository: registration)()
    }
    #expect(registration.calls == [.syncOnConnection])
  }
}
