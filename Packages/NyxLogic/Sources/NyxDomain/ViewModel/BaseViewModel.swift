import NyxFoundation
import NyxL10n
import Observation
import os

/// The base of the screens' view models.
///
/// It holds the last error a job failed with (`error`), runs jobs that turn a failure into that
/// error (`launchWithErrorHandling`), and forwards an error to the app-wide `ErrorHandler` when the
/// banner should show.
///
/// A job runs in a `Task` on the main actor, as Android's `viewModelScope` runs on the main
/// dispatcher. The view model keeps every job it starts: `clear()` cancels them all and refuses
/// later ones, as Android cancels `viewModelScope` when the `ViewModelStore` clears the view model,
/// and then calls `onCleared()`. Releasing the view model cancels its jobs too, but a running job
/// holds its view model until it ends, so the owner of a screen calls `clear()` when the screen
/// leaves for good.
///
/// It lives in NyxDomain, the one module every feature module depends on whose own dependencies
/// hold `AppError` (NyxFoundation) and `FrameTooLargeError` (NyxProtocol), which the error mapping
/// needs. It uses Observation only, not SwiftUI.
@MainActor
@Observable
open class BaseViewModel {
  /// The error of the last failed job, as an `AppError`, until `clearError()`: Android's `error`
  /// flow.
  public private(set) var error: AppError?

  /// Where an error goes to show as the app-wide banner: Android's injected `globalErrorHandler`.
  /// Nil, as an uninitialised `lateinit` is on Android, sends nothing.
  public let globalErrorHandler: (any ErrorHandler)?

  /// The log of this view model's area. Lines carry no identifiers, names, PINs or message
  /// text; an error is written by its type.
  public let log: NyxLog

  private let jobs = ViewModelJobs()

  /// The sink the view models made while it is bound write to, in place of the unified log: the
  /// seam of a feature module's tests, whose view models cannot hand this class a log, as
  /// Android's tests read `ShadowLog`. Bound with `withValue` around the making of the view model,
  /// which keeps its log for good.
  @TaskLocal static var testLogSink: (any LogSink)?

  /// A view model that logs under `logCategory` and sends banners to `globalErrorHandler`.
  public init(logCategory: NyxLog.Category, globalErrorHandler: (any ErrorHandler)? = nil) {
    if let sink = Self.testLogSink {
      self.log = NyxLog(logCategory, sink: sink, debugLevelsEnabled: true)
    } else {
      self.log = NyxLog(logCategory)
    }
    self.globalErrorHandler = globalErrorHandler
  }

  /// A view model that writes to `log`, for tests.
  init(log: NyxLog, globalErrorHandler: (any ErrorHandler)? = nil) {
    self.log = log
    self.globalErrorHandler = globalErrorHandler
  }

  deinit {
    jobs.cancelAll()
  }

  /// How many of the jobs this view model started have not ended yet. A test waits on it as
  /// kotlinx-coroutines-test's `advanceUntilIdle()` waits for the main dispatcher's queue.
  public var runningJobCount: Int { jobs.count }

  /// Runs `block` as a job of this view model.
  ///
  /// An error `block` throws goes to `handleError(_:showGlobalBanner:)`; `CancellationError` ends
  /// the job quietly, as Android rethrows a `CancellationException`. A job started after
  /// `clear()`, or cancelled before it starts, never runs `block`.
  ///
  /// - Parameter showGlobalBanner: whether a failure shows the app-wide banner; false by default.
  @discardableResult
  public func launchWithErrorHandling(
    showGlobalBanner: Bool = false,
    _ block: @escaping @MainActor () async throws -> Void
  ) -> Task<Void, Never> {
    launch { [weak self] in
      do {
        try await block()
      } catch is CancellationError {
        // Expected when the screen goes away: no error, no banner.
      } catch {
        self?.handleError(error, showGlobalBanner: showGlobalBanner)
      }
    }
  }

  /// Tells the person about a failure of something they asked for, in the screen's own words
  /// (`AppError.actionFailed`): kept as `error` and sent to the banner, with a Retry button when
  /// `retry` is given.
  public func showBanner(_ error: AppError, retry: (@MainActor @Sendable () -> Void)? = nil) {
    self.error = error
    globalErrorHandler?.handleError(
      error, actionLabel: retry.map { _ in L10n.string(.errorActionRetry) }, action: retry)
  }

  /// Turns `error` into an `AppError` (`toAppError()`), keeps it as `error`, and sends it to the
  /// global error handler when `showGlobalBanner` is true. A suppressed banner is logged instead,
  /// by the error's type.
  public func handleError(_ error: any Error, showGlobalBanner: Bool = true) {
    let appError = error.toAppError()
    self.error = appError

    if showGlobalBanner, let globalErrorHandler {
      globalErrorHandler.handleError(appError)
    } else if !showGlobalBanner {
      log.warning("Suppressed error banner: \(errorTypeName(error))")
    }
  }

  /// Clears `error`, once the screen has shown it.
  public func clearError() {
    error = nil
  }

  /// Cancels every job of this view model, refuses the jobs started after it, and calls
  /// `onCleared()`: what Android's `ViewModel.clear()` does when the screen leaves for good.
  public func clear() {
    jobs.cancelAll()
    onCleared()
  }

  /// Called once by `clear()`, after the jobs are cancelled: Android's `onCleared()`. A subclass
  /// overrides it to drop what it holds; this one does nothing.
  open func onCleared() {}

  /// Starts `body` as a job on the main actor and keeps it until it ends.
  private func launch(_ body: @escaping @MainActor () async -> Void) -> Task<Void, Never> {
    let jobs = jobs
    let id = jobs.reserveID()
    let task = Task { @MainActor in
      defer { jobs.remove(id) }
      // A task cancelled before it starts still runs, unlike a cancelled Kotlin `launch`.
      guard !Task.isCancelled else { return }
      await body()
    }
    // The task runs on the main actor, which this method holds, so it cannot end before it is
    // kept here.
    jobs.keep(task, id: id)
    return task
  }
}

/// The jobs of one view model: Android's `viewModelScope`. Safe from any thread, so the view
/// model's `deinit` can cancel them.
final class ViewModelJobs: Sendable {
  private struct State {
    var nextID = 0
    var tasks: [Int: Task<Void, Never>] = [:]
    var isCleared = false
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  /// How many kept jobs have not ended.
  var count: Int { state.withLock { $0.tasks.count } }

  /// The id of the next job.
  func reserveID() -> Int {
    state.withLock { state in
      defer { state.nextID += 1 }
      return state.nextID
    }
  }

  /// Keeps `task` under `id`, or cancels it when the jobs were cancelled already.
  func keep(_ task: Task<Void, Never>, id: Int) {
    let kept = state.withLock { state -> Bool in
      guard !state.isCleared else { return false }
      state.tasks[id] = task
      return true
    }
    if !kept { task.cancel() }
  }

  /// Forgets the job `id`, which has ended.
  func remove(_ id: Int) {
    state.withLock { _ = $0.tasks.removeValue(forKey: id) }
  }

  /// Cancels every kept job and every job kept from now on.
  func cancelAll() {
    let tasks = state.withLock { state -> [Task<Void, Never>] in
      state.isCleared = true
      return Array(state.tasks.values)
    }
    for task in tasks { task.cancel() }
  }
}
