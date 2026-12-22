import Foundation
import NyxDomain
import NyxFoundation
import Observation

/// Where the new phone's transfer is.
public enum RestoreTransferPhase: Sendable, Equatable, CustomStringConvertible {
  /// The camera is looking for the old phone's code.
  case scanning

  case connecting

  /// Paired: the user types `sas` on the old phone.
  case showingDigits(sas: String)

  /// The old phone confirmed; the archive is arriving and being restored.
  case receiving(bytes: Int64)

  /// The account is restored, but the old phone could not be told, so it is not erased and will
  /// not erase itself. This phone opens only once the user has read that.
  case oldPhoneNotTold

  /// The phase by its name only: the digits are not for a log.
  public var description: String {
    switch self {
    case .scanning: "scanning"
    case .connecting: "connecting"
    case .showingDigits: "showingDigits"
    case .receiving: "receiving"
    case .oldPhoneNotTold: "oldPhoneNotTold"
    }
  }
}

/// What the new phone's transfer screen shows.
public struct RestoreTransferUiState: Sendable, Equatable {
  public var phase: RestoreTransferPhase
  /// Why the last attempt failed: shown under the scanner, which is back for another try.
  public var error: RestoreNotice?

  public init(phase: RestoreTransferPhase = .scanning, error: RestoreNotice? = nil) {
    self.phase = phase
    self.error = error
  }
}

/// One-shot requests to the screen.
public enum RestoreTransferEvent: Sendable, Equatable {
  case goHome

  /// The user left the transfer, or the restored account could not be opened.
  case goWelcome
}

/// The state machine of the new phone in a phone-to-phone transfer, reached after PIN setup: scan,
/// connect, show the six digits, receive and restore, then tell the old phone and open Home. The
/// old phone is told for up to a minute; if it cannot be, this phone still opens, after a notice
/// that the old one must be erased by hand. A failed attempt returns to the scanner with the
/// reason, and only a cancel leaves.
///
/// Nothing starts in the initializer: the session starts with the first scanned code.
@MainActor
@Observable
public final class RestoreTransferViewModel: BaseViewModel {
  /// The acknowledgement is tried this many times, `acknowledgementRetry` apart: about a minute.
  static let acknowledgementAttempts = 31
  static let acknowledgementRetry = Duration.seconds(2)

  public private(set) var state = RestoreTransferUiState()
  /// True when the phone has no passcode: the screen warns, and the transfer goes on. Read once,
  /// as the screen opens; the state is replaced at each step, so the flag is not part of it.
  public let showNoScreenLockWarning: Bool

  @ObservationIgnored public let events = ViewModelEvents<RestoreTransferEvent>()

  @ObservationIgnored private let sessions: any TransferSessions
  @ObservationIgnored private let restoreFromTransfer: RestoreFromTransferUseCase
  @ObservationIgnored private let setupCompletion: any SetupCompletionHandling
  @ObservationIgnored private let flow: RestoreFlowStore
  @ObservationIgnored private let clock: any Clock<Duration>

  @ObservationIgnored private var receiver: (any TransferReceiver)?
  @ObservationIgnored private var job: Task<Void, Never>?
  @ObservationIgnored private var stateJob: Task<Void, Never>?
  @ObservationIgnored private var ended = false
  @ObservationIgnored private var attempt = 0

  public init(
    sessions: any TransferSessions,
    restoreFromTransfer: RestoreFromTransferUseCase,
    setupCompletion: any SetupCompletionHandling,
    flow: RestoreFlowStore,
    hasSecureLockScreenUseCase: any NoParamsSyncUseCase<Bool>,
    clock: any Clock<Duration> = ContinuousClock(),
    globalErrorHandler: (any ErrorHandler)? = nil
  ) {
    self.sessions = sessions
    self.restoreFromTransfer = restoreFromTransfer
    self.setupCompletion = setupCompletion
    self.flow = flow
    self.clock = clock
    // A state that cannot be read is no warning
    showNoScreenLockWarning = !((try? hasSecureLockScreenUseCase()) ?? true)
    super.init(logCategory: .backup, globalErrorHandler: globalErrorHandler)
  }

  /// The camera read `code`. Only the first one counts; the text is never logged or kept.
  public func onQrScanned(_ code: String) {
    if receiver != nil || ended { return }
    let session = sessions.newReceiver()
    receiver = session
    attempt += 1
    let thisAttempt = attempt
    setPhase(.connecting)
    observe(session, thisAttempt)
    job = launchWithErrorHandling { [self] in
      do {
        try await session.connect(qr: code)
        let link = try await session.awaitChannel()
        defer { link.key.wipe() }
        let result = await restoreFromTransfer(
          input: link.stream, key: link.key,
          progress: { [weak self] progress in
            Task { @MainActor in self?.progressed(progress.bytes) }
          })
        // A cancelled session fails the restore: a cancel has its own ending.
        try Task.checkCancellation()
        switch result {
        case .success: try await finish(session)
        case .failed(let failure): end(.backup(failure), session, thisAttempt)
        }
      } catch let cancellation as CancellationError {
        throw cancellation
      } catch let exception as DeviceTransferException {
        end(.transfer(exception.failure), session, thisAttempt)
      } catch {
        log.warning("Transfer failed: \(errorTypeName(error))")
        end(.transfer(.io), session, thisAttempt)
      }
    }
  }

  /// The user leaves: the session ends and Welcome opens with nothing carried.
  public func onCancelClicked() {
    if ended { return }
    ended = true
    receiver?.cancel()
    job?.cancel()
    stateJob?.cancel()
    flow.clear()
    events.send(.goWelcome)
  }

  /// The user has read that the old phone is still full: this phone opens.
  public func onOldPhoneNoticeRead() {
    guard case .oldPhoneNotTold = state.phase, let session = receiver else { return }
    receiver = nil
    job = launchWithErrorHandling { [self] in try await openSession(session) }
  }

  public override func onCleared() {
    if !ended { receiver?.cancel() }
  }

  private func observe(_ session: any TransferReceiver, _ thisAttempt: Int) {
    stateJob = launchWithErrorHandling { [self] in
      for await transferState in session.observeState() {
        switch transferState {
        case .paired(let sas):
          setPhase(.showingDigits(sas: sas))
        case .confirmed:
          setPhase(.receiving(bytes: 0))
        case .streaming(let bytes):
          switch state.phase {
          case .receiving, .showingDigits: setPhase(.receiving(bytes: bytes))
          default: break
          }
        case .failed(let reason):
          end(.transfer(reason), session, thisAttempt)
        default:
          break
        }
      }
    }
  }

  private func progressed(_ bytes: Int64) {
    if case .receiving(let before) = state.phase, bytes > before {
      setPhase(.receiving(bytes: bytes))
    }
  }

  private func finish(_ session: any TransferReceiver) async throws {
    if ended { return }
    ended = true
    // The account is on this phone: tell the old phone first. It stops its mediator socket for the
    // whole transfer, and this phone opens its own session (the AUTH with the new epoch) only once
    // the acknowledgement is out, so the two never hold the account's socket at once.
    let told = try await acknowledge(session)
    // The session is over: nothing it reports from here on is for the screen.
    stateJob?.cancel()
    if told {
      try await openSession(session)
      return
    }
    // The account is here already, so this phone cannot be refused. The mediator's epoch check
    // stops the old phone from using it, but it keeps the data until it is erased, and only the
    // user can do that now. The connection the failed tries left open is dropped.
    session.cancel()
    state = RestoreTransferUiState(phase: .oldPhoneNotTold)
  }

  /// Sends the acknowledgement, again every `acknowledgementRetry` for about a minute while the old
  /// phone does not answer. False when it never did.
  private func acknowledge(_ session: any TransferReceiver) async throws -> Bool {
    for attempt in 1...Self.acknowledgementAttempts {
      do {
        try await session.sendImported()
        return true
      } catch let cancellation as CancellationError {
        throw cancellation
      } catch {
        log.warning("Acknowledgement not sent: \(errorTypeName(error))")
      }
      if attempt < Self.acknowledgementAttempts {
        try await clock.sleep(for: Self.acknowledgementRetry)
      }
    }
    return false
  }

  private func openSession(_ session: any TransferReceiver) async throws {
    do {
      try await setupCompletion.onSetupCompleted()
    } catch let cancellation as CancellationError {
      throw cancellation
    } catch {
      // The archive is restored but the session did not open: leave through Welcome, as any other
      // failed transfer does, so the screen is not left waiting.
      log.warning("Session not started after the transfer: \(errorTypeName(error))")
      session.cancel()
      flow.fail(.transfer(.io))
      events.send(.goWelcome)
      return
    }
    flow.clear()
    events.send(.goHome)
  }

  /// The attempt failed. Before the archive began to arrive the scanner comes back with the
  /// reason, the PIN stays. Once it did, the importer's undo has cleared the PIN with everything
  /// else it wrote, so the flow ends on Welcome with the reason, as a failed restore of a file
  /// does. A late report from an attempt already ended is dropped.
  private func end(_ notice: RestoreNotice, _ session: any TransferReceiver, _ thisAttempt: Int) {
    if ended || thisAttempt != attempt { return }
    attempt += 1
    let archiveBegan =
      switch (state.phase, notice) {
      case (.receiving, _), (_, .backup): true
      default: false
      }
    session.cancel()
    stateJob?.cancel()
    job?.cancel()
    receiver = nil
    if archiveBegan {
      ended = true
      flow.fail(notice)
      events.send(.goWelcome)
      return
    }
    state = RestoreTransferUiState(phase: .scanning, error: notice)
  }

  private func setPhase(_ phase: RestoreTransferPhase) {
    if !ended { state = RestoreTransferUiState(phase: phase) }
  }
}
