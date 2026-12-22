import NyxFoundation
import Testing
import os

@testable import NyxDomain

/// `RecoverInterruptedRestoreUseCase`. Ported from nyx-android's
/// `RecoverInterruptedRestoreUseCaseTest`.
@Suite(.timeLimit(.minutes(1)))
struct RecoverInterruptedRestoreUseCaseTests {
  private final class FakeRecovery: RestoreRecovery {
    struct Failure: Error {}

    private let pending: Bool
    private let failure: (any Error)?
    private let recoveries = OSAllocatedUnfairLock(initialState: 0)

    init(pending: Bool, failure: (any Error)? = nil) {
      self.pending = pending
      self.failure = failure
    }

    var recoveryCount: Int { recoveries.withLock { $0 } }

    func isPending() -> Bool { pending }

    func recover() async throws {
      recoveries.withLock { $0 += 1 }
      if let failure { throw failure }
    }
  }

  @Test("recovers when a restore is pending")
  func recoversWhenPending() async throws {
    let recovery = FakeRecovery(pending: true)

    try await RecoverInterruptedRestoreUseCase(recovery: recovery)()

    #expect(recovery.recoveryCount == 1)
  }

  @Test("touches nothing when no restore is pending")
  func touchesNothingWhenNotPending() async throws {
    let recovery = FakeRecovery(pending: false)

    try await RecoverInterruptedRestoreUseCase(recovery: recovery)()

    #expect(recovery.recoveryCount == 0)
  }

  @Test("a recovery that fails never blocks the PIN or the unlock")
  func failingRecoveryNeverBlocks() async throws {
    let recovery = FakeRecovery(pending: true, failure: FakeRecovery.Failure())

    try await RecoverInterruptedRestoreUseCase(recovery: recovery)()

    #expect(recovery.recoveryCount == 1)
  }

  @Test("a recovery that fails is logged by its type and not by its text")
  func logsTheTypeOnly() async throws {
    struct Leaky: Error, CustomStringConvertible { var description: String { "/private/path/x" } }
    let sink = RecordingSink()
    let recovery = FakeRecovery(pending: true, failure: Leaky())

    try await RecoverInterruptedRestoreUseCase(
      recovery: recovery, log: NyxLog(.backup, sink: sink))()

    #expect(sink.messages == ["Interrupted restore not recovered: Leaky"])
  }

  @Test("a cancelled recovery is passed on, as Android rethrows its CancellationException")
  func cancellationIsPassedOn() async {
    let recovery = FakeRecovery(pending: true, failure: CancellationError())

    await #expect(throws: CancellationError.self) {
      try await RecoverInterruptedRestoreUseCase(recovery: recovery)()
    }
    #expect(recovery.recoveryCount == 1)
  }

  private final class RecordingSink: LogSink {
    private let lines = OSAllocatedUnfairLock<[String]>(initialState: [])

    var messages: [String] { lines.withLock { $0 } }

    func write(_ level: NyxLog.Level, category: String, message: String) {
      lines.withLock { $0.append(message) }
    }
  }
}
