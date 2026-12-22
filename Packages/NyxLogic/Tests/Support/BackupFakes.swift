import Foundation
import NyxDomain
import os

// Stand-ins for the ports the backup and transfer screens' view models take: the foreground hold
// that nyx-android's `RecordingForeground` records, and the picked file and the file to write
// (`BackupInput`, `BackupOutput`).

/// A `TransferForeground` that records what it was asked, as nyx-android's `RecordingForeground`:
/// "start sending=true" and "stop". `expire()` is the system taking the background time back.
public final class RecordingForeground: TransferForeground {
  private struct State {
    var calls: [String] = []
    var expiries: [@Sendable () -> Void] = []
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  public init() {}

  public var calls: [String] { state.withLock { $0.calls } }

  public func start(sending: Bool, onExpiry: @escaping @Sendable () -> Void) {
    state.withLock {
      $0.calls.append("start sending=\(sending)")
      $0.expiries.append(onExpiry)
    }
  }

  public func stop() {
    state.withLock { $0.calls.append("stop") }
  }

  /// The system ended the grace period: every expiry action runs.
  public func expire() {
    let expiries = state.withLock { $0.expiries }
    for expiry in expiries { expiry() }
  }
}

/// A `BackupOutput` over a `FakeArchiveSink`, which records how it was used: `discarded` and
/// `delivered` count the calls, `opens` the opens. `deliverAnswer` is what `deliver()` returns,
/// `opensSink` whether `open()` gives a sink.
public final class FakeBackupOutput: BackupOutput {
  private struct State {
    var opens = 0
    var delivered = 0
    var discarded = 0
    var deliverAnswer = true
    var opensSink: Bool
    var deliveredWhileHeld: (@Sendable () -> Void)?
  }

  public let sink = FakeArchiveSink()
  private let state: OSAllocatedUnfairLock<State>

  public init(opensSink: Bool = true) {
    state = OSAllocatedUnfairLock(initialState: State(opensSink: opensSink))
  }

  public var opens: Int { state.withLock { $0.opens } }
  public var delivered: Int { state.withLock { $0.delivered } }
  public var discarded: Int { state.withLock { $0.discarded } }

  public var deliverAnswer: Bool {
    get { state.withLock { $0.deliverAnswer } }
    set { state.withLock { $0.deliverAnswer = newValue } }
  }

  /// Runs inside `deliver()`, before it answers: what is true while the picker is up.
  public var onDeliver: (@Sendable () -> Void)? {
    get { state.withLock { $0.deliveredWhileHeld } }
    set { state.withLock { $0.deliveredWhileHeld = newValue } }
  }

  public func open() -> (any ArchiveByteSink)? {
    state.withLock { state in
      state.opens += 1
      return state.opensSink ? sink : nil
    }
  }

  public func deliver() async -> Bool {
    let (answer, hook) = state.withLock { state -> (Bool, (@Sendable () -> Void)?) in
      state.delivered += 1
      return (state.deliverAnswer, state.deliveredWhileHeld)
    }
    hook?()
    return answer
  }

  public func discard() {
    state.withLock { $0.discarded += 1 }
  }
}

/// A `BackupInput` that opens `opening` each time: a source over `bytes` by default.
public final class FakeBackupInput: BackupInput {
  private let opening: @Sendable () -> BackupInputOpening

  public init(_ opening: @escaping @Sendable () -> BackupInputOpening) {
    self.opening = opening
  }

  /// A file of four bytes, as Android's tests give `BackupInput { ByteArrayInputStream(ByteArray(4)) }`.
  public convenience init(bytes: Data = Data(count: 4)) {
    self.init { .opened(FakeArchiveSource(bytes)) }
  }

  public func open() -> BackupInputOpening { opening() }
}

/// A `SetupCompletionHandling` that records its calls: the session start Android's tests verify on
/// a mocked `AuthenticationStateManager`. `failure` makes each call throw it. `onCall` runs inside
/// each call, to look at what the view model has done by then.
@MainActor
public final class FakeSetupCompletion: SetupCompletionHandling {
  public private(set) var callCount = 0
  public var failure: (any Error)?
  public var onCall: (@MainActor () -> Void)?
  public private(set) var setupCompletedStates: [Bool] = []

  public init() {}

  public func setSetupCompletedState(_ completed: Bool) {
    setupCompletedStates.append(completed)
  }

  public func onSetupCompleted() async throws {
    callCount += 1
    onCall?()
    if let failure { throw failure }
  }
}

/// A `RestoreRecovery` that records its calls: the mocked `RecoverInterruptedRestoreUseCase` of
/// nyx-android's tests, as the real use case over a recovery that counts. `onRecover` runs inside
/// each recovery, to look at what the caller has done by then, and `gate` holds each recovery until
/// the test opens it.
public final class FakeRestoreRecovery: RestoreRecovery {
  private struct State {
    var pending: Bool
    var recoveries = 0
    var onRecover: @Sendable () -> Void = {}
    var gate: TestGate?
  }

  private let state: OSAllocatedUnfairLock<State>

  public init(pending: Bool = true) {
    state = OSAllocatedUnfairLock(initialState: State(pending: pending))
  }

  /// How many times a recovery ran.
  public var recoveryCount: Int { state.withLock { $0.recoveries } }

  public var onRecover: @Sendable () -> Void {
    get { state.withLock { $0.onRecover } }
    set { state.withLock { $0.onRecover = newValue } }
  }

  public var gate: TestGate? {
    get { state.withLock { $0.gate } }
    set { state.withLock { $0.gate = newValue } }
  }

  public func isPending() -> Bool { state.withLock { $0.pending } }

  public func recover() async throws {
    let (hook, gate) = state.withLock { state -> (@Sendable () -> Void, TestGate?) in
      state.recoveries += 1
      return (state.onRecover, state.gate)
    }
    hook()
    try await gate?.wait()
  }
}
