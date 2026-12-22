import Foundation
import NyxDomain
import NyxFoundation
import Observation
import os

/// Where the "Restore from backup file" screen is.
public enum RestoreFilePhase: Sendable, Equatable {
  /// No file chosen yet.
  case pickFile

  /// A file is chosen; waiting for its recovery phrase.
  case passphrase

  case restoring(bytes: Int64)
}

/// What the "Restore from backup file" screen shows.
public struct RestoreFileUiState: Sendable, Equatable {
  public var phase: RestoreFilePhase
  /// Set after a phrase that did not open the file; the user may try another.
  public var wrongPassphrase: Bool
  /// What is wrong with the phrase as typed; it was refused before the file was opened.
  public var problem: PhraseProblem?

  public init(
    phase: RestoreFilePhase = .pickFile, wrongPassphrase: Bool = false,
    problem: PhraseProblem? = nil
  ) {
    self.phase = phase
    self.wrongPassphrase = wrongPassphrase
    self.problem = problem
  }
}

/// One-shot requests to the screen.
public enum RestoreFileEvent: Sendable, Equatable {
  case openPicker

  /// The restore finished: the account is on this phone.
  case goHome

  /// The restore failed for good; Welcome shows why.
  case goWelcome
}

/// The state machine of "Restore from backup file", reached after PIN setup: nyx-android's
/// `RestoreFileViewModel`.
///
/// A phrase that is not twelve words of the list with a matching checksum is refused before the
/// file is opened. A wrong phrase refuses before anything is written, so the user stays here and
/// tries another. Every other failure has reset onboarding already (`RestoreBackupUseCase`), so
/// the flow ends: Welcome opens with the reason.
///
/// The typed text and the canonical phrase are Swift strings, which cannot be wiped in place as
/// Android's `CharArray`s are; the view model keeps none past the call.
@MainActor
@Observable
public final class RestoreFileViewModel: BaseViewModel {
  /// How many completions of the word being typed the screen offers.
  static let suggestionCount = 4

  public private(set) var state = RestoreFileUiState()
  /// True when the phone has no passcode: the screen warns, and the restore goes on. Read once, as
  /// the screen opens; the state is replaced at each step, so the flag is not part of it.
  public let showNoScreenLockWarning: Bool

  @ObservationIgnored public let events = ViewModelEvents<RestoreFileEvent>()

  @ObservationIgnored private let restoreBackup: RestoreBackupUseCase
  @ObservationIgnored private let setupCompletion: any SetupCompletionHandling
  @ObservationIgnored private let flow: RestoreFlowStore
  @ObservationIgnored private let foreground: any TransferForeground
  @ObservationIgnored private let wordlist: RecoveryWordlist
  @ObservationIgnored private var input: (any BackupInput)?
  @ObservationIgnored private var job: Task<Void, Never>?

  /// The system took the background time back while the restore ran: its cancel is a failure to
  /// show, not the user leaving.
  @ObservationIgnored private var expiredInBackground = false

  public init(
    restoreBackup: RestoreBackupUseCase,
    setupCompletion: any SetupCompletionHandling,
    flow: RestoreFlowStore,
    foreground: any TransferForeground,
    wordlist: RecoveryWordlist,
    hasSecureLockScreenUseCase: any NoParamsSyncUseCase<Bool>,
    globalErrorHandler: (any ErrorHandler)? = nil
  ) {
    self.restoreBackup = restoreBackup
    self.setupCompletion = setupCompletion
    self.flow = flow
    self.foreground = foreground
    self.wordlist = wordlist
    // A state that cannot be read is no warning
    showNoScreenLockWarning = !((try? hasSecureLockScreenUseCase()) ?? true)
    super.init(logCategory: .backup, globalErrorHandler: globalErrorHandler)
  }

  public func onChooseFileClicked() {
    events.send(.openPicker)
  }

  /// The picker returned `file`; nil when it was dismissed.
  public func onFileChosen(_ file: (any BackupInput)?) {
    guard let file, !isRestoring else { return }
    input = file
    state = RestoreFileUiState(phase: .passphrase)
  }

  /// Words that start with `prefix`, for the word being typed.
  public func suggestions(for prefix: String) -> [String] {
    wordlist.startingWith(prefix, limit: Self.suggestionCount)
  }

  /// The user tapped Restore with the `typed` phrase.
  ///
  /// - Returns: whether the restore started. A phrase that is not valid sets
  ///   `RestoreFileUiState.problem` and touches neither the file nor the key derivation.
  @discardableResult
  public func onRestoreClicked(typed: String) -> Bool {
    guard let file = input, job == nil, !isRestoring else { return false }
    let phrase: RecoveryPhrase
    switch wordlist.parse(typed) {
    case .failure(let problem):
      state.problem = problem
      return false
    case .success(let parsed):
      phrase = parsed
    }
    let passphrase = phrase.canonical()
    phrase.wipe()
    state = RestoreFileUiState(phase: .restoring(bytes: 0))
    expiredInBackground = false
    job = launchWithErrorHandling { [self] in
      defer { job = nil }
      // Under the hold, so a restore of a large archive outlives a short absence from the screen.
      // No session exists yet on a fresh install, so no app lock can cut it.
      foreground.start(
        sending: false,
        onExpiry: { [weak self] in
          Task { @MainActor in self?.expired() }
        })
      defer { foreground.stop() }
      let result = await restore(file, passphrase: passphrase)
      switch result {
      case .success:
        // A restore that committed is kept, whatever cancelled the job in the same instant.
        do {
          try await finish()
        } catch is CancellationError {
          throw CancellationError()
        } catch {
          // The archive is restored but the session did not open: the flow ends as a failed one.
          log.warning("Session not started after the restore: \(errorTypeName(error))")
          onFailed(.io(cause: errorTypeName(error)))
        }
      case .failed(let failure):
        // The archive reports a cancelled restore as an I/O failure. The user leaving has been
        // routed by `onCancelClicked()`. An expiry has not: the importer undid its writes and
        // cleared the PIN, so there is no passphrase step to go back to and the flow ends.
        if Task.isCancelled && !expiredInBackground {
          // The restore was undone, and the user's leaving is routed here, once it is known that
          // it was: a restore that committed goes on to the app (above) and is never left behind
          // on Welcome.
          flow.clear()
          events.send(.goWelcome)
          return
        }
        onFailed(failure)
      }
    }
    return true
  }

  /// The user left the restore: back to Welcome, nothing carried. While a restore runs it is
  /// cancelled and the route follows its end: a restore that already committed cannot be taken
  /// back, so it goes on to the app and no Welcome is sent before it.
  public func onCancelClicked() {
    if let running = job {
      running.cancel()
      return
    }
    flow.clear()
    events.send(.goWelcome)
  }

  public override func onCleared() {
    job?.cancel()
  }

  private var isRestoring: Bool {
    if case .restoring = state.phase { return true }
    return false
  }

  private func restore(
    _ file: any BackupInput, passphrase: String
  ) async -> BackupResult<BackupSummary> {
    // Off the main actor: opening waits for a file the system still has to download, and for any
    // coordinated writer of it. A cancel does not wait for it: the open goes on in its own task,
    // and a source it hands over after the cancel is dropped.
    let opened = OpeningHandOff()
    Task.detached(priority: .userInitiated) {
      let opening = file.open()
      if !opened.complete(opening), case .opened(let source) = opening { source.cancel() }
    }
    let opening = await withTaskCancellationHandler {
      await opened.value()
    } onCancel: {
      opened.complete(.unavailable)
    }
    switch opening {
    case .opened(let source):
      return await restoreBackup(
        input: source, passphrase: passphrase,
        progress: { [weak self] progress in
          Task { @MainActor in self?.progressed(progress.bytes) }
        })
    case .notAnArchive:
      return .failed(.corrupt)
    case .unavailable:
      return .failed(.io())
    }
  }

  private func progressed(_ bytes: Int64) {
    if case .restoring(let before) = state.phase, bytes > before {
      state.phase = .restoring(bytes: bytes)
    }
  }

  /// The system took the background time back: the restore stops and what it wrote is undone,
  /// onboarding's PIN with it, so the flow ends in a failure on Welcome.
  private func expired() {
    guard isRestoring else { return }
    expiredInBackground = true
    job?.cancel()
  }

  private func finish() async throws {
    // The same step the onboarding takes at its end: opens the session and Navia. A task of its
    // own, so a job cancelled as the restore committed does not cut the session's start short.
    let setupCompletion = setupCompletion
    try await Task { @MainActor in try await setupCompletion.onSetupCompleted() }.value
    flow.clear()
    events.send(.goHome)
  }

  private func onFailed(_ failure: BackupFailure) {
    if failure == .wrongPassphrase {
      state = RestoreFileUiState(phase: .passphrase, wrongPassphrase: true)
      return
    }
    flow.fail(.backup(failure))
    events.send(.goWelcome)
  }
}

/// The answer of `BackupInput.open()`, handed from the task that opens the file to the one that
/// waits for it, and settled once: by the open, or by a cancel that no longer waits for it.
private final class OpeningHandOff: Sendable {
  private struct State {
    var opening: BackupInputOpening?
    var waiter: CheckedContinuation<BackupInputOpening, Never>?
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  /// Settles the hand-off with `opening`, unless it is settled.
  ///
  /// - Returns: true when this call settled it.
  @discardableResult
  func complete(_ opening: BackupInputOpening) -> Bool {
    let waiter = state.withLock { state -> CheckedContinuation<BackupInputOpening, Never>?? in
      guard state.opening == nil else { return nil }
      state.opening = opening
      defer { state.waiter = nil }
      return .some(state.waiter)
    }
    guard let waiter else { return false }
    waiter?.resume(returning: opening)
    return true
  }

  func value() async -> BackupInputOpening {
    await withCheckedContinuation { continuation in
      let settled = state.withLock { state -> BackupInputOpening? in
        if let opening = state.opening { return opening }
        state.waiter = continuation
        return nil
      }
      if let settled { continuation.resume(returning: settled) }
    }
  }
}
