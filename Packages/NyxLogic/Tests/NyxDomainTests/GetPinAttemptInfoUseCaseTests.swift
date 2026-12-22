import NyxFoundation
import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// `GetPinAttemptInfoUseCase`: the repository's attempt information passes through unchanged.
/// Ported from nyx-android's `GetPinAttemptInfoUseCaseTest`; a Swift stream is read once, so
/// "multiple flow collections work independently" reads two streams of two calls (see Use case
/// streams in parity.md).
@Suite(.timeLimit(.minutes(1)))
struct GetPinAttemptInfoUseCaseTests {
  private let securityRepository = FakeSecurityRepository()

  private var getPinAttemptInfo: GetPinAttemptInfoUseCase {
    GetPinAttemptInfoUseCase(securityRepository: securityRepository)
  }

  /// Makes the repository stream `info` once, to each call.
  private func stubAttemptInfo(_ info: PinAttemptInfo) {
    securityRepository.stubPinAttemptInfo { TestStreams.of(info) }
  }

  @Test("invoke returns flow from security repository")
  func passesTheRepositoryStream() async throws {
    stubAttemptInfo(
      PinAttemptInfo(
        failedAttempts: 2, remainingAttempts: 3, isLockedOut: false, remainingLockoutSeconds: 0))

    let emitted = try #require(try await first(getPinAttemptInfo()))

    #expect(emitted.failedAttempts == 2)
    #expect(emitted.remainingAttempts == 3)
    #expect(!emitted.isLockedOut)
    #expect(emitted.remainingLockoutSeconds == 0)
  }

  @Test("flow emits initial clean state")
  func cleanState() async throws {
    stubAttemptInfo(PinAttemptInfo())

    let emitted = try #require(try await first(getPinAttemptInfo()))

    #expect(emitted.failedAttempts == 0)
    #expect(emitted.remainingAttempts == 6)  // The default
    #expect(!emitted.isLockedOut)
    #expect(emitted.remainingLockoutSeconds == 0)
  }

  @Test("flow emits lockout state correctly")
  func lockoutState() async throws {
    stubAttemptInfo(
      PinAttemptInfo(
        failedAttempts: 0, remainingAttempts: 5, isLockedOut: true, remainingLockoutSeconds: 300))

    let emitted = try #require(try await first(getPinAttemptInfo()))

    #expect(emitted.failedAttempts == 0)
    #expect(emitted.remainingAttempts == 5)
    #expect(emitted.isLockedOut)
    #expect(emitted.remainingLockoutSeconds == 300)
  }

  @Test("flow emits partial attempts state")
  func partialAttempts() async throws {
    stubAttemptInfo(
      PinAttemptInfo(
        failedAttempts: 3, remainingAttempts: 2, isLockedOut: false, remainingLockoutSeconds: 0))

    let emitted = try #require(try await first(getPinAttemptInfo()))

    #expect(emitted.failedAttempts == 3)
    #expect(emitted.remainingAttempts == 2)
    #expect(!emitted.isLockedOut)
  }

  @Test("flow handles different lockout durations")
  func lockoutDurations() async throws {
    for seconds: Int64 in [60, 300, 1_800, 3_600, 86_400] {
      stubAttemptInfo(
        PinAttemptInfo(
          failedAttempts: 0, remainingAttempts: 5, isLockedOut: true,
          remainingLockoutSeconds: seconds))

      let emitted = try #require(try await first(getPinAttemptInfo()))

      #expect(emitted.remainingLockoutSeconds == seconds, "Seconds for lockout duration")
      #expect(emitted.isLockedOut, "Should be locked out for \(seconds) seconds")
    }
  }

  @Test("flow handles boundary values correctly")
  func boundaryValues() async throws {
    let cases = [
      (0, 6, "No failed attempts"),
      (1, 4, "One failed attempt"),
      (4, 1, "Four failed attempts - last chance"),
      (5, 0, "Maximum attempts reached"),
    ]
    for (failed, remaining, description) in cases {
      stubAttemptInfo(
        PinAttemptInfo(
          failedAttempts: failed, remainingAttempts: remaining, isLockedOut: false,
          remainingLockoutSeconds: 0))

      let emitted = try #require(try await first(getPinAttemptInfo()))

      #expect(emitted.failedAttempts == failed, "Failed attempts for: \(description)")
      #expect(emitted.remainingAttempts == remaining, "Remaining attempts for: \(description)")
    }
  }

  @Test("multiple flow collections work independently")
  func independentCollections() async throws {
    stubAttemptInfo(PinAttemptInfo(failedAttempts: 1, remainingAttempts: 4, isLockedOut: false))

    let firstCollection = try #require(try await first(getPinAttemptInfo()))
    let secondCollection = try #require(try await first(getPinAttemptInfo()))

    #expect(firstCollection.failedAttempts == secondCollection.failedAttempts)
    #expect(firstCollection.remainingAttempts == secondCollection.remainingAttempts)
    #expect(firstCollection.isLockedOut == secondCollection.isLockedOut)
  }

  @Test("use case acts as transparent pass-through")
  func passThrough() async throws {
    let original = PinAttemptInfo(
      failedAttempts: 2, remainingAttempts: 3, isLockedOut: false, remainingLockoutSeconds: 0)
    stubAttemptInfo(original)

    let emitted = try #require(try await first(getPinAttemptInfo()))

    #expect(emitted == original)
  }

  // MARK: Not on Android

  @Test("should let a failed read of the attempts end the stream with its error")
  func failedReadEndsTheStream() async {
    securityRepository.stubPinAttemptInfo { TestStreams.failing(TestFailure("store unreadable")) }

    await #expect(throws: TestFailure("store unreadable")) {
      _ = try await first(getPinAttemptInfo())
    }
  }
}
