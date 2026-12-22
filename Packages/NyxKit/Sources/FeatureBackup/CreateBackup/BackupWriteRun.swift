import Foundation
import NyxDomain
import NyxFoundation
import os

/// Where the backup file write is.
public enum BackupWriteState: Sendable, Equatable {
  /// Nothing is being written and no outcome is waiting to be seen.
  case idle

  /// The file is being written; `bytes` is how much of the archive is out.
  case working(bytes: Int64)

  case done(BackupSummary)

  case failed(BackupFailure)
}

/// The write of the backup file.
///
/// It lives in the app container, not in the screen's view model. The app lock clears the screens
/// at its deadline; a write that ended there would leave a partial file on a phone whose owner
/// only locked it. The write holds the session open (`BackupWorkHold`) until it ends, and the
/// screen observes `observeState()` and shows it again after the next unlock. A finished outcome
/// stays until the user has seen it (`markSeen()`, `screenGone()`).
///
/// It is a `BaseViewModel` only for its job bookkeeping; nothing ever clears it.
@MainActor
public final class BackupWriteRun: BaseViewModel {
  private let createBackup: CreateBackupUseCase
  private let foreground: any TransferForeground
  private let workHold: BackupWorkHold
  private let stateCell = StateCell<BackupWriteState>(.idle)

  private var job: Task<Void, Never>?
  private var outcomeSeen = false
  /// Whether the system took the background time back from the running write, as opposed to the
  /// person cancelling it.
  private var wasInterrupted = false

  public init(
    createBackup: CreateBackupUseCase,
    foreground: any TransferForeground,
    workHold: BackupWorkHold,
    globalErrorHandler: (any ErrorHandler)? = nil
  ) {
    self.createBackup = createBackup
    self.foreground = foreground
    self.workHold = workHold
    super.init(logCategory: .backup, globalErrorHandler: globalErrorHandler)
  }

  public var state: BackupWriteState { stateCell.value }

  /// The state now, then each change.
  public func observeState() -> AsyncStream<BackupWriteState> { stateCell.observe() }

  /// Whether there is anything to show a user who comes back: a running write, or an outcome
  /// nobody has seen.
  public var hasStateToShow: Bool { state != .idle }

  /// Writes the archive to the file `output` opens, sealed with `passphrase`. A write already
  /// running keeps its file: this one is refused and its file discarded.
  public func start(output: any BackupOutput, passphrase: String, includeMedia: Bool) {
    if case .working = state {
      output.discard()
      return
    }
    outcomeSeen = false
    wasInterrupted = false
    stateCell.value = .working(bytes: 0)
    // Taken here and not in the job: a lock that comes before the job's first turn would close
    // the session under the write. The job always runs to its `defer`, as nothing cancels it
    // before it starts and this object is never cleared.
    workHold.acquire()
    job = launchWithErrorHandling { [self] in
      defer {
        workHold.release()
        foreground.stop()
        job = nil
      }
      // The hold's expiry cancels this job: the system took the background time back.
      foreground.start(
        sending: true,
        onExpiry: { [weak self] in
          Task { @MainActor in
            self?.wasInterrupted = true
            self?.cancel()
          }
        })
      var succeeded = false
      defer { if !succeeded { output.discard() } }
      let (result, delivered) = await write(
        output: output, passphrase: passphrase, includeMedia: includeMedia)
      // The archive reports a cancelled write as an I/O failure: a cancel is not a failure.
      if Task.isCancelled {
        stateCell.value = wasInterrupted ? .failed(.interrupted) : .idle
        return
      }
      switch result {
      case .success(let summary) where delivered:
        succeeded = true
        stateCell.value = .done(summary)
      case .success:
        // The picker was dismissed: the file went nowhere, and the phrase is still to be saved.
        stateCell.value = .idle
      case .failed(let failure):
        stateCell.value = .failed(failure)
      }
    }
  }

  /// Stops a running write; the file is removed and the state returns to `.idle`.
  public func cancel() {
    job?.cancel()
  }

  /// Ends a running write before the data it reads is erased, and returns once it has stopped.
  public func stopForErase() async {
    let running = job
    cancel()
    await running?.value
  }

  /// Clears a finished outcome; a running write is left alone.
  public func acknowledge() {
    if case .working = state { return }
    stateCell.value = .idle
    outcomeSeen = false
  }

  /// The screen showed the user how the write ended.
  public func markSeen() {
    switch state {
    case .done, .failed: outcomeSeen = true
    case .idle, .working: break
    }
  }

  /// The screen is gone. An outcome the user has seen is cleared; one they have not (the lock
  /// cleared the screen first) stays for the next visit.
  public func screenGone() {
    if outcomeSeen { acknowledge() }
  }

  /// Writes the archive, and offers the finished file to the user: the result, and whether the
  /// file went where the user chose.
  private func write(
    output: any BackupOutput, passphrase: String, includeMedia: Bool
  ) async -> (result: BackupResult<BackupSummary>, delivered: Bool) {
    guard let sink = output.open() else { return (.failed(.io()), false) }
    let delivery = OSAllocatedUnfairLock(initialState: false)
    let result = await createBackup(
      output: sink, passphrase: passphrase, includeMedia: includeMedia,
      progress: { [weak self] progress in
        Task { @MainActor in self?.progressed(progress.bytes) }
      },
      delivered: {
        // A backup cancelled before the file is offered, or while the picker is up, is not one
        // the user kept
        guard !Task.isCancelled else { return false }
        let delivered = await output.deliver() && !Task.isCancelled
        delivery.withLock { $0 = delivered }
        return delivered
      })
    return (result, delivery.withLock { $0 })
  }

  private func progressed(_ bytes: Int64) {
    if case .working(let before) = state, bytes > before {
      stateCell.value = .working(bytes: bytes)
    }
  }
}
