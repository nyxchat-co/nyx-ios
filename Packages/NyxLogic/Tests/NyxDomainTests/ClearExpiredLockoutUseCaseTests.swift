import NyxFoundation
import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// `ClearExpiredLockoutUseCase`: it hands the call to the repository and lets its failures
/// through. Ported from nyx-android's `ClearExpiredLockoutUseCaseTest`.
@Suite(.timeLimit(.minutes(1)))
struct ClearExpiredLockoutUseCaseTests {
  private let securityRepository = FakeSecurityRepository()

  private var clearExpiredLockout: ClearExpiredLockoutUseCase {
    ClearExpiredLockoutUseCase(securityRepository: securityRepository)
  }

  @Test("clearing lockouts completes successfully under normal conditions")
  func clears() async throws {
    try await clearExpiredLockout()

    #expect(securityRepository.calls == [.clearExpiredLockout])
  }

  @Test(
    "a failure of the repository, system or database, reaches the caller",
    arguments: ["System error during lockout clearing", "Database unavailable"])
  func failurePropagates(message: String) async {
    securityRepository.stubClearExpiredLockout { throw TestFailure(message) }

    await #expect(throws: TestFailure(message)) {
      try await clearExpiredLockout()
    }
  }

  @Test("clearing lockouts is safe to call multiple times")
  func safeToRepeat() async throws {
    for _ in 0..<3 { try await clearExpiredLockout() }

    #expect(securityRepository.calls == Array(repeating: .clearExpiredLockout, count: 3))
  }

  @Test("system recovers gracefully after transient errors")
  func recoversAfterTransientError() async throws {
    let replies = Replies<TestFailure?>(TestFailure("Transient network error"), nil)
    securityRepository.stubClearExpiredLockout {
      if let failure = replies.next() { throw failure }
    }

    await #expect(throws: TestFailure("Transient network error")) {
      try await clearExpiredLockout()
    }
    try await clearExpiredLockout()  // Succeeds
  }
}
