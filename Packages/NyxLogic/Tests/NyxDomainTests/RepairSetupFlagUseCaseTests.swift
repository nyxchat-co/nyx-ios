import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// The setup flag a PIN brings back: written only when it is lost, and a failed write never stops
/// the login.
@Suite(.timeLimit(.minutes(1)))
struct RepairSetupFlagUseCaseTests {
  private let userRepository = FakeUserRepository()

  @Test(
    "writes the flag only when it is lost",
    arguments: [(false, true), (true, false)])
  func writesWhenLost(setupComplete: Bool, repairs: Bool) async throws {
    userRepository.stub { $0.isSetupComplete = { setupComplete } }

    try await RepairSetupFlagUseCase(userRepository: userRepository)()

    #expect(userRepository.calls.contains(.repairSetupFlag) == repairs)
  }

  @Test("swallows a read that fails")
  func failedReadIsSwallowed() async throws {
    struct Unreadable: Error {}
    userRepository.stub { $0.isSetupComplete = { throw Unreadable() } }

    try await RepairSetupFlagUseCase(userRepository: userRepository)()

    #expect(!userRepository.calls.contains(.repairSetupFlag))
  }
}
