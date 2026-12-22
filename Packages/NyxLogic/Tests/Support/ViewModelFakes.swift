import NyxDomain
import NyxFoundation
import os

// Stand-ins for what the screens' view models take: use cases that answer as a test stubs them,
// as nyx-android's tests stub a use case with Mockito, an error handler that records the banners,
// and a wait for a view model's jobs, kotlinx-coroutines-test's `advanceUntilIdle()`.

/// A use case that records the parameters it is called with and answers as stubbed: a value, an
/// error it throws, or an answer of the test's own. It answers its first stub until a test stubs
/// another.
public final class StubUseCase<Params: Sendable, Output: Sendable>: UseCase, Sendable {
  public typealias Answer = @Sendable (Params) async throws -> Output

  private struct State {
    var calls: [Params] = []
    var answer: Answer
  }

  private let state: OSAllocatedUnfairLock<State>

  /// A use case that returns `output`.
  public convenience init(_ output: Output) {
    self.init(answer: { _ in output })
  }

  /// A use case that throws `error`.
  public convenience init(throwing error: any Error & Sendable) {
    self.init(answer: { _ in throw error })
  }

  /// A use case that answers with `answer`.
  public init(answer: @escaping Answer) {
    state = OSAllocatedUnfairLock(uncheckedState: State(answer: answer))
  }

  /// The parameters of every call so far, in order.
  public var calls: [Params] { state.withLockUnchecked { $0.calls } }

  /// Returns `output` from now on.
  public func stub(_ output: Output) {
    stub(answer: { _ in output })
  }

  /// Throws `error` from now on.
  public func stub(throwing error: any Error & Sendable) {
    stub(answer: { _ in throw error })
  }

  /// Answers with `answer` from now on.
  public func stub(answer: @escaping Answer) {
    state.withLockUnchecked { $0.answer = answer }
  }

  public func callAsFunction(_ params: Params) async throws -> Output {
    let answer = state.withLockUnchecked { state in
      state.calls.append(params)
      return state.answer
    }
    return try await answer(params)
  }
}

/// A use case without parameters that counts its calls and answers as stubbed, as
/// `StubUseCase` does.
public final class StubNoParamsUseCase<Output: Sendable>: NoParamsUseCase, Sendable {
  public typealias Answer = @Sendable () async throws -> Output

  private struct State {
    var callCount = 0
    var answer: Answer
  }

  private let state: OSAllocatedUnfairLock<State>

  /// A use case that returns `output`.
  public convenience init(_ output: Output) {
    self.init(answer: { output })
  }

  /// A use case that throws `error`.
  public convenience init(throwing error: any Error & Sendable) {
    self.init(answer: { throw error })
  }

  /// A use case that answers with `answer`.
  public init(answer: @escaping Answer) {
    state = OSAllocatedUnfairLock(uncheckedState: State(answer: answer))
  }

  /// How many times it has been called.
  public var callCount: Int { state.withLockUnchecked { $0.callCount } }

  /// Returns `output` from now on.
  public func stub(_ output: Output) {
    stub(answer: { output })
  }

  /// Throws `error` from now on.
  public func stub(throwing error: any Error & Sendable) {
    stub(answer: { throw error })
  }

  /// Answers with `answer` from now on.
  public func stub(answer: @escaping Answer) {
    state.withLockUnchecked { $0.answer = answer }
  }

  public func callAsFunction() async throws -> Output {
    let answer = state.withLockUnchecked { state in
      state.callCount += 1
      return state.answer
    }
    return try await answer()
  }
}

/// A synchronous use case without parameters that counts its calls and answers as stubbed, as
/// `StubNoParamsUseCase` does.
public final class StubNoParamsSyncUseCase<Output: Sendable>: NoParamsSyncUseCase, Sendable {
  public typealias Answer = @Sendable () throws -> Output

  private struct State {
    var callCount = 0
    var answer: Answer
  }

  private let state: OSAllocatedUnfairLock<State>

  /// A use case that returns `output`.
  public convenience init(_ output: Output) {
    self.init(answer: { output })
  }

  /// A use case that throws `error`.
  public convenience init(throwing error: any Error & Sendable) {
    self.init(answer: { throw error })
  }

  /// A use case that answers with `answer`.
  public init(answer: @escaping Answer) {
    state = OSAllocatedUnfairLock(uncheckedState: State(answer: answer))
  }

  /// How many times it has been called.
  public var callCount: Int { state.withLockUnchecked { $0.callCount } }

  /// Returns `output` from now on.
  public func stub(_ output: Output) {
    stub(answer: { output })
  }

  /// Throws `error` from now on.
  public func stub(throwing error: any Error & Sendable) {
    stub(answer: { throw error })
  }

  /// Answers with `answer` from now on.
  public func stub(answer: @escaping Answer) {
    state.withLockUnchecked { $0.answer = answer }
  }

  public func callAsFunction() throws -> Output {
    let answer = state.withLockUnchecked { state in
      state.callCount += 1
      return state.answer
    }
    return try answer()
  }
}

/// A `SyncUseCase` that answers with a value of the test's choosing and records its parameters:
/// the stand-in for a mocked `SyncUseCase` in nyx-android's tests.
public final class StubSyncUseCase<Params: Sendable, Output: Sendable>: SyncUseCase, Sendable {
  public typealias Answer = @Sendable (Params) throws -> Output

  private struct State {
    var calls: [Params] = []
    var answer: Answer
  }

  private let state: OSAllocatedUnfairLock<State>

  /// A use case that returns `output`.
  public convenience init(_ output: Output) {
    self.init(answer: { _ in output })
  }

  /// A use case that answers with `answer`.
  public init(answer: @escaping Answer) {
    state = OSAllocatedUnfairLock(uncheckedState: State(answer: answer))
  }

  /// The parameters of every call so far, in order.
  public var calls: [Params] { state.withLockUnchecked { $0.calls } }

  /// Throws `error` from now on.
  public func stub(throwing error: any Error & Sendable) {
    state.withLockUnchecked { $0.answer = { _ in throw error } }
  }

  public func callAsFunction(_ params: Params) throws -> Output {
    let answer = state.withLockUnchecked { state in
      state.calls.append(params)
      return state.answer
    }
    return try answer(params)
  }
}

/// An `ErrorHandler` that records the errors it is handed, as a test verifies a mocked
/// `ErrorHandler` on Android. It also queues them on `errorEvents`.
public final class RecordingErrorHandler: ErrorHandler {
  public let errorEvents: AsyncStream<ErrorEvent>
  private let continuation: AsyncStream<ErrorEvent>.Continuation
  private let recorded = OSAllocatedUnfairLock<[AppError]>(initialState: [])

  public init() {
    (errorEvents, continuation) = AsyncStream.makeStream(of: ErrorEvent.self)
  }

  /// Every error handled so far, in order, as `AppError`s.
  public var errors: [AppError] { recorded.withLockUnchecked { $0 } }

  public func handleError(
    _ error: AppError,
    actionLabel: String?,
    action: (@MainActor @Sendable () -> Void)?
  ) {
    recorded.withLockUnchecked { $0.append(error) }
    continuation.yield(ErrorEvent(error: error, actionLabel: actionLabel, action: action))
  }

  public func handleError(
    _ error: any Error,
    actionLabel: String?,
    action: (@MainActor @Sendable () -> Void)?
  ) {
    handleError(error.toAppError(), actionLabel: actionLabel, action: action)
  }
}

/// Runs `viewModel`'s jobs until none is left, moving `clock` to the next deadline whenever every
/// job left is asleep on it: kotlinx-coroutines-test's `advanceUntilIdle()`, which runs the queued
/// work and skips virtual time ahead. It waits in real time for at most `timeout`, in case a job
/// waits on something else.
///
/// `parkedJobs` is how many jobs never end by design, an observer of a stream that stays open: the
/// view model counts as idle with that many left, where Android's test dispatcher is idle with a
/// collector suspended.
///
/// - Returns: false when the time ran out first.
@MainActor
@discardableResult
public func advanceUntilIdle(
  _ viewModel: BaseViewModel,
  clock: TestClock? = nil,
  parkedJobs: Int = 0,
  timeout: Duration = .seconds(60)
) async -> Bool {
  let deadline = ContinuousClock.now.advanced(by: timeout)
  while ContinuousClock.now < deadline {
    if Task.isCancelled { return false }
    let running = viewModel.runningJobCount
    if running <= parkedJobs { return true }
    if let clock, clock.sleeperCount >= running, let next = clock.nextDeadline {
      clock.advance(to: next)
    }
    await Task.yield()
  }
  return false
}

/// Runs `viewModel`'s jobs until every job left is asleep on `clock`, without moving it:
/// kotlinx-coroutines-test's `runCurrent()`. `parkedJobs` are the jobs that never end, as for
/// `advanceUntilIdle`.
///
/// - Returns: false when the time ran out first.
@MainActor
@discardableResult
public func runCurrent(
  _ viewModel: BaseViewModel,
  clock: TestClock,
  parkedJobs: Int = 0,
  timeout: Duration = .seconds(60)
) async -> Bool {
  let deadline = ContinuousClock.now.advanced(by: timeout)
  while ContinuousClock.now < deadline {
    if Task.isCancelled { return false }
    if clock.sleeperCount >= viewModel.runningJobCount - parkedJobs { return true }
    await Task.yield()
  }
  return false
}

/// A `QrErrorProvider` that records the messages it is handed, as a test verifies a mocked
/// `QrErrorProvider` on Android. It also queues them on `qrErrors`.
public final class RecordingQrErrorProvider: QrErrorProvider {
  public let qrErrors: AsyncStream<BannerMessage>
  private let continuation: AsyncStream<BannerMessage>.Continuation
  private let recorded = OSAllocatedUnfairLock<[BannerMessage]>(initialState: [])

  public init() {
    (qrErrors, continuation) = AsyncStream.makeStream(of: BannerMessage.self)
  }

  /// Every message shown so far, in order.
  public var messages: [BannerMessage] { recorded.withLock { $0 } }

  public func showQrError(_ message: BannerMessage) {
    recorded.withLock { $0.append(message) }
    continuation.yield(message)
  }
}
