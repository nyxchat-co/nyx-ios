import NyxFoundation
import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// `NaviaInitializer`, the auth-driven Navia lifecycle state machine, driven entirely through the
/// `NaviaRepository` interface: nyx-android's `NaviaInitializerTest`.
///
/// A recording log sink stands in for Robolectric's log shadow, which is how the type-only
/// failure logs are asserted.
///
/// Three Android tests have no iOS counterpart. The two `UnsatisfiedLinkError` ones pin a JNA
/// branch the port does not have, since the Navia framework links at build time. "cleanupOnLogout
/// resets to Uninitialized even when close throws" has nothing to throw: `NaviaRepository.close()`
/// does not throw on iOS. Android's cancelled-close test becomes "a cancelled cleanup still closes
/// Navia and resets to Uninitialized".
@Suite(.timeLimit(.minutes(1)))
struct NaviaInitializerTests {
  private let naviaRepository = FakeNaviaRepository()
  private let logSink = RecordingLogSink()
  private let initializer: NaviaInitializer

  init() {
    initializer = NaviaInitializer(
      naviaRepository: naviaRepository,
      log: NyxLog(.navia, sink: logSink, debugLevelsEnabled: true))
  }

  private var initializeCalls: Int { naviaRepository.calls.filter { $0 == .initialize }.count }
  private var closeCalls: Int { naviaRepository.calls.filter { $0 == .close }.count }

  private func givenInitializeThrows(_ error: any Error) {
    naviaRepository.stub { stubs in stubs.initialize = { throw error } }
  }

  @Test("initialize success moves state to Initialized and returns true")
  func initializes() async throws {
    let result = try await initializer.initializeForAuthenticatedUser()

    #expect(result)
    #expect(initializer.naviaState == .initialized)
    #expect(initializer.isNaviaReady)
    #expect(initializeCalls == 1)
  }

  @Test("second initialize call is a no-op once Initialized")
  func secondCallNoOp() async throws {
    _ = try await initializer.initializeForAuthenticatedUser()
    let second = try await initializer.initializeForAuthenticatedUser()

    #expect(second)
    #expect(initializeCalls == 1)
  }

  @Test("native library failure from the real NaviaManager path lands in the generic error branch")
  func nativeLibraryFailure() async throws {
    // The message the Navia manager reports when its native library fails to load, so this is the
    // error state users actually see.
    givenInitializeThrows(
      TestFailure("Native library loading failed. This is likely a build configuration issue."))

    let result = try await initializer.initializeForAuthenticatedUser()

    #expect(!result)
    #expect(
      initializer.naviaState
        == .error(
          message:
            "Failed to initialize Navia: Native library loading failed. This is likely a build configuration issue."
        ))
    #expect(!initializer.isNaviaReady)
  }

  @Test("should log a failed initialise by its type only")
  func logsTypeOnly() async throws {
    // A failure whose message carries an identifier.
    givenInitializeThrows(
      TestFailure("open failed for did:peer:2.Ez6LSbysY2xFMRpGMhb7tFTLMpeuPRaqaWM1yECx2AtzE3KCc"))

    _ = try await initializer.initializeForAuthenticatedUser()

    // The log names the type, with neither the message nor the error.
    #expect(logSink.messages(at: .error) == ["Failed to initialize Navia: TestFailure"])
  }

  @Test("initialize propagates cancellation and resets to Uninitialized instead of Error")
  func cancellation() async {
    // The caller's task is cancelled mid-initialization (logout or app lock while warming up).
    givenInitializeThrows(CancellationError())

    await #expect(throws: CancellationError.self) {
      _ = try await initializer.initializeForAuthenticatedUser()
    }

    // Neither an error for the UI to surface nor a stuck initializing state.
    #expect(initializer.naviaState == .uninitialized)
    #expect(!initializer.isNaviaReady)
  }

  @Test("cleanupOnLogout closes the repository when Initialized and resets to Uninitialized")
  func cleanupWhenInitialized() async throws {
    _ = try await initializer.initializeForAuthenticatedUser()

    await initializer.cleanupOnLogout()

    #expect(closeCalls == 1)
    #expect(initializer.naviaState == .uninitialized)
  }

  @Test("cleanupOnLogout closes Navia even when it was never initialized")
  func cleanupNeverInitialized() async {
    // Closing is idempotent, and the state is no proof that Navia is closed.
    await initializer.cleanupOnLogout()

    #expect(closeCalls == 1)
    #expect(initializer.naviaState == .uninitialized)
  }

  @Test("cleanupOnLogout closes Navia when the state is Error")
  func cleanupFromError() async throws {
    // The initialise failed, and the mediator dial may have opened Navia lazily since.
    givenInitializeThrows(TestFailure("initialise failed"))
    #expect(try await !initializer.initializeForAuthenticatedUser())
    guard case .error = initializer.naviaState else {
      Issue.record("Expected the error state, was \(initializer.naviaState)")
      return
    }

    // The app locks.
    await initializer.cleanupOnLogout()

    // Navia is closed all the same.
    #expect(closeCalls == 1)
    #expect(initializer.naviaState == .uninitialized)
  }

  @Test("a cancelled cleanup still closes Navia and resets to Uninitialized")
  func cancelledCleanup() async throws {
    _ = try await initializer.initializeForAuthenticatedUser()
    let gate = TestGate()
    let cleanup = Task {
      try? await gate.wait()
      await initializer.cleanupOnLogout()
    }

    // The logout's task is cancelled before the cleanup runs.
    cleanup.cancel()
    gate.open()
    await cleanup.value

    #expect(closeCalls == 1)
    #expect(initializer.naviaState == .uninitialized)
  }

  @Test("retryInitialization re-runs initialize from the Error state")
  func retryFromError() async throws {
    let attempts = Replies<Bool>(false, true)
    naviaRepository.stub { stubs in
      stubs.initialize = {
        if !attempts.next() { throw TestFailure("first attempt failed") }
      }
    }
    _ = try await initializer.initializeForAuthenticatedUser()

    let retried = try await initializer.retryInitialization()

    #expect(retried)
    #expect(initializer.naviaState == .initialized)
    #expect(initializeCalls == 2)
  }

  @Test("retryInitialization returns false and skips initialize outside the Error state")
  func retryOutsideError() async throws {
    let fromUninitialized = try await initializer.retryInitialization()
    _ = try await initializer.initializeForAuthenticatedUser()
    let fromInitialized = try await initializer.retryInitialization()

    #expect(!fromUninitialized)
    #expect(!fromInitialized)
    #expect(initializeCalls == 1)
  }

  @Test("should give an observer the current state, then the latest one, as a StateFlow does")
  func observesStates() async throws {
    var states = initializer.observeNaviaState().makeAsyncIterator()
    #expect(await states.next() == .uninitialized)

    _ = try await initializer.initializeForAuthenticatedUser()

    // Conflated: a reader that was not reading meanwhile sees where the states ended up.
    #expect(await states.next() == .initialized)
  }

  @Test("waitUntilInitialized returns at once when Navia is initialized")
  func waitReturnsWhenInitialized() async throws {
    _ = try await initializer.initializeForAuthenticatedUser()

    try await initializer.waitUntilInitialized()
  }

  @Test("waitUntilInitialized waits through initializing and an error for the initialise")
  func waitsForTheInitialise() async throws {
    // Given - a first attempt that fails, so the state passes through error
    givenInitializeThrows(TestFailure("open failed"))
    #expect(try await !initializer.initializeForAuthenticatedUser())
    let waiter = Task { try await initializer.waitUntilInitialized() }
    await Task.yield()

    // When - the retry succeeds
    naviaRepository.stub { stubs in stubs.initialize = {} }
    _ = try await initializer.retryInitialization()

    // Then
    try await waiter.value
  }

  @Test("waitUntilInitialized throws CancellationError when the caller is cancelled first")
  func waitIsCancellable() async {
    let waiter = Task { try await initializer.waitUntilInitialized() }
    await Task.yield()

    waiter.cancel()

    await #expect(throws: CancellationError.self) { try await waiter.value }
  }
}
