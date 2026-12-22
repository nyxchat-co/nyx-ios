import Foundation
import NyxPushCore
import NyxTestSupport
import Testing

@testable import NyxPush

/// Pins the install's token reset (`docs/protocols/push.md`, "What a woken app does") where it
/// runs, in the token of the install's first registration (`PushTokens.tokenForRegistration()`):
/// the token is deleted before the fresh one is fetched, the install marker lives in the push
/// state's directory, which no backup carries, and survives a new process, a restored install (no
/// marker there) replaces its token again, and a failed replacement leaves the install unmarked, so
/// the next registration tries again. Nothing runs it before a registration needs a token. The port
/// of nyx-android's `PushTokensTest`; the cases under "iOS" pin the deletion, which has no Firebase
/// Installation to delete, and the marker's backup exclusion and file protection.
@Suite(.timeLimit(.minutes(1)))
final class PushTokensTests {
  private let folder = TemporaryFolder()
  private let client = RecordingTokenClient(fixedToken: "fresh-token")

  private var base: URL { folder.url.appending(path: "group", directoryHint: .isDirectory) }
  private var marker: URL { base.appending(path: "push/install_marker") }

  /// The token calls and the push state of one process on `base`.
  private func tokens(_ base: URL? = nil) -> PushTokens {
    PushTokens(client: client, store: PushStateStore(baseDirectory: base ?? self.base))
  }

  @Test(
    "should replace the install's token at its first registration, deleting before it fetches")
  func firstRegistrationReplaces() async throws {
    // When
    let token = try await tokens().tokenForRegistration()

    // Then - and the token is recorded with a registration owed
    #expect(client.calls == ["delete", "fetch"])
    #expect(token == "fresh-token")
    let state = PushStateStore(baseDirectory: base).read()
    #expect(state.token == "fresh-token")
    #expect(state.apnsContacted)
    #expect(await client.isRegistered())
    #expect(state.pendingRegister)
  }

  @Test(
    "should keep the install marker in the push state's directory, so a later process only fetches"
  )
  func markerSurvivesProcess() async throws {
    // Given
    _ = try await tokens().tokenForRegistration()
    client.clearCalls()

    // When - a registration of a later process
    _ = try await tokens().tokenForRegistration()

    // Then
    #expect(client.calls == ["fetch"])
    #expect(isFile(marker))
  }

  @Test(
    "should replace the token again on a restored install, whose push state directory has no marker"
  )
  func restoredInstallReplaces() async throws {
    // Given - the marker of one install
    _ = try await tokens(folder.url.appending(path: "first")).tokenForRegistration()
    client.clearCalls()

    // When - a restore lands on a device whose push state directory has none
    _ = try await tokens(folder.url.appending(path: "restored")).tokenForRegistration()

    // Then
    #expect(client.calls == ["delete", "fetch"])
  }

  @Test(
    "should leave the install unmarked when the replacement fails, so the next registration tries again"
  )
  func failedReplacementUnmarked() async throws {
    // Given
    client.deleteFailure = TestFailure("APNs unavailable")
    let tokens = tokens()

    // When / Then - nothing was fetched and the install is unmarked
    await #expect(throws: TestFailure("APNs unavailable")) {
      try await tokens.tokenForRegistration()
    }
    #expect(client.calls == ["delete"])
    #expect(!exists(marker))

    // When - the next registration, APNs back
    client.deleteFailure = nil
    _ = try await tokens.tokenForRegistration()

    // Then
    #expect(client.calls == ["delete", "delete", "fetch"])
    #expect(isFile(marker))
  }

  @Test("should touch no file and no APNs until a registration asks")
  func nothingUntilAsked() {
    // When
    _ = tokens()

    // Then
    #expect(client.calls.isEmpty)
    #expect(!exists(base))
  }

  // MARK: - iOS

  @Test("should exclude the marker's directory from backups and protect the marker")
  func markerProtection() async throws {
    // When
    _ = try await tokens().tokenForRegistration()

    // Then
    let directory = try base.appending(path: "push").resourceValues(forKeys: [
      .isExcludedFromBackupKey
    ])
    #expect(directory.isExcludedFromBackup == true)
    let protection = try marker.resourceValues(forKeys: [.fileProtectionKey]).fileProtection
    #expect(protection == .completeUntilFirstUserAuthentication)
  }

  @Test("should unregister the install and drop the recorded token when one is on record")
  func deleteAllWithToken() async throws {
    // Given
    let tokens = tokens()
    _ = try await tokens.tokenForRegistration()
    client.clearCalls()

    // When
    try await tokens.deleteAll()

    // Then
    #expect(client.calls == ["delete"])
    #expect(PushStateStore(baseDirectory: base).read().token == nil)
  }

  @Test("should unregister an install the system says is registered, without a recorded token")
  func deleteAllRegisteredWithoutToken() async throws {
    // Given - a token that never reached the push state
    client.registered = true

    // When
    try await tokens().deleteAll()

    // Then
    #expect(client.calls == ["delete"])
  }

  @Test("should contact no APNs to delete when the install holds no token")
  func deleteAllWithoutToken() async throws {
    // When
    try await tokens().deleteAll()

    // Then
    #expect(client.calls.isEmpty)
    #expect(!exists(base))
  }

  @MainActor
  @Test(
    "should unregister an install whose token fetch was cancelled before the system registered it")
  func deleteAllAfterCancelledFetch() async throws {
    // Given - a fetch over the real client, cancelled while the system has not registered the
    // install yet, and a registration the system would only answer later
    let registration = FakeRemoteNotificationRegistration()
    registration.registers = false
    let apns = APNsTokenClient(
      registration: registration, onNewToken: { _ in }, log: RecordingLogSink().log(.push),
      clock: TestClock())
    let store = PushStateStore(baseDirectory: base)
    try store.makeDirectory()
    try Data().write(to: marker)
    let tokens = PushTokens(client: apns, store: store)
    let fetch = Task { try await tokens.tokenForRegistration() }
    #expect(await waitUntil { apns.waiterCount == 1 })
    fetch.cancel()
    await #expect(throws: CancellationError.self) { try await fetch.value }
    // What the deletion decided on before: no token on record, and the system says the install
    // is not registered
    #expect(store.read().token == nil)
    #expect(!registration.isRegisteredForRemoteNotifications)

    // When
    try await tokens.deleteAll()

    // Then - the install is unregistered, and nothing is left to delete
    #expect(registration.unregisterCalls == 1)
    #expect(!store.read().apnsContacted)
  }

  @Test("should record that APNs may be contacted before a fetch, and keep it when it is cancelled")
  func contactedBeforeFetch() async throws {
    // Given - a fetch that is cancelled before APNs answers
    let gate = TestGate()
    client.fetchGate = gate
    let tokens = tokens()
    let fetch = Task { try await tokens.tokenForRegistration() }
    #expect(await waitUntil { client.calls == ["delete", "fetch"] })

    // Then - recorded while the fetch is out
    #expect(PushStateStore(baseDirectory: base).read().apnsContacted)

    // When
    fetch.cancel()
    await #expect(throws: CancellationError.self) { try await fetch.value }
    client.registered = false

    // Then - kept, so the deletion still unregisters the install
    try await tokens.deleteAll()
    #expect(client.calls == ["delete", "fetch", "delete"])
  }

  @Test("should keep the recorded token when its deletion fails, so the next call tries again")
  func deleteAllFailureKeepsToken() async throws {
    // Given
    let tokens = tokens()
    _ = try await tokens.tokenForRegistration()
    client.deleteFailure = TestFailure("APNs unavailable")

    // When / Then
    await #expect(throws: TestFailure("APNs unavailable")) { try await tokens.deleteAll() }
    #expect(PushStateStore(baseDirectory: base).read().token == "fresh-token")
  }

  @Test("should unregister and fetch again when the token is replaced after a refusal")
  func replaceToken() async throws {
    // Given
    let tokens = tokens()
    _ = try await tokens.tokenForRegistration()
    client.clearCalls()

    // When
    let token = try await tokens.replaceToken()

    // Then
    #expect(client.calls == ["delete", "fetch"])
    #expect(token == "fresh-token")
  }

  @Test("should owe no registration for a token fetched while the registration is being withdrawn")
  func tokenWhileOff() async throws {
    // Given
    let store = PushStateStore(baseDirectory: base)
    try store.update { state in
      var next = state
      next.pendingUnregister = true
      return next
    }

    // When
    _ = try await tokens().tokenForRegistration()

    // Then - the token is recorded and the unregister stays owed
    let state = store.read()
    #expect(state.token == "fresh-token")
    #expect(!state.pendingRegister)
    #expect(state.pendingUnregister)
  }
}
