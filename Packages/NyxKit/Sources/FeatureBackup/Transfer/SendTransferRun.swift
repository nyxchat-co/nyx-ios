import CoreGraphics
import Foundation
import NyxDesignSystem
import NyxDomain
import NyxFoundation
import Observation

/// Why the old phone's transfer ended without erasing the phone: nyx-android's `SendFailure`,
/// renamed because FeatureChat's attachments have a `SendFailure` of their own.
public enum SendTransferFailure: Sendable, Equatable {
  case transfer(DeviceTransferFailure)

  /// The archive could not be written to the new phone.
  case archive

  /// The new phone never said the import was committed. This phone is untouched.
  case noAcknowledgement

  /// The new phone has the account, but erasing this phone failed.
  case retireFailed
}

/// Where the old phone's transfer is.
public enum SendTransferPhase: Sendable, Equatable {
  /// The explainer; nothing is listening.
  case explainer

  /// Opening the listener.
  case starting

  /// The QR is up; `secondsLeft` counts down its window. `qr` is nil when it could not be drawn.
  case showingQr(qr: CGImage?, secondsLeft: Int)

  /// Paired: the user types the six digits the new phone shows.
  case enterDigits(wrongEntries: Int)

  /// The archive is going out.
  case sending(bytes: Int64)

  /// Written; waiting for the new phone's acknowledgement.
  case waitingForNewPhone

  case closingWhistles

  case erasing

  /// The phone is erased and the app is on Welcome: seen at most for a frame.
  case done

  case failed(SendTransferFailure)

  /// Phases in which the screen stays on and Back is held.
  public var isBusy: Bool {
    switch self {
    case .starting, .showingQr, .enterDigits, .sending, .waitingForNewPhone, .closingWhistles,
      .erasing:
      true
    case .explainer, .done, .failed:
      false
    }
  }
}

/// What the old phone's transfer screen shows.
public struct SendTransferUiState: Sendable, Equatable {
  public var phase: SendTransferPhase

  public init(phase: SendTransferPhase = .explainer) {
    self.phase = phase
  }
}

/// The state machine of "Transfer to a new phone" on the old phone: nyx-android's
/// `SendTransferRun`.
///
/// It lives in the app container, not in the screen's view model: the app lock clears every
/// screen at its deadline, and a transfer cut off there would leave the new phone activated with
/// no acknowledgement to erase this one. The screen observes `state` and forwards the user's taps
/// (`SendTransferViewModel`); leaving the screen, or the lock, ends nothing. The transfer ends in
/// `.done`, `.failed` or the user's cancel, and a failure stays until the user has seen it, so a
/// user who comes back after an unlock finds it.
///
/// It is a `BaseViewModel` only for its job bookkeeping and error handling; nothing ever clears it.
///
/// The order that matters:
///  1. the user confirms the six digits;
///  2. the open whistles are closed (they need the mediator socket, and cannot move to the new
///     phone);
///  3. the mediator socket goes down and stays down (`SocketHold`), so no message reaches this
///     phone after the archive was cut: the mediator keeps it queued for the new phone;
///  4. the archive is sent, and the new phone's acknowledgement awaited;
///  5. only on that acknowledgement is the phone erased (`RetireDeviceUseCase`).
///
/// Every failure before the acknowledgement cancels the session, lifts the socket hold and
/// reconnects, and leaves the phone as it was (minus the whistles, which closing cannot undo).
///
/// Nothing starts in the initializer: the session starts with `start(closeOpenWhistles:)`.
@MainActor
@Observable
public final class SendTransferRun: BaseViewModel {
  /// The QR is drawn at this many pixels.
  static let qrSizePixels = 720

  public private(set) var state = SendTransferUiState()

  @ObservationIgnored private let sessions: any TransferSessions
  @ObservationIgnored private let sendArchive: SendTransferArchiveUseCase
  @ObservationIgnored private let retireDevice: RetireDeviceUseCase
  @ObservationIgnored private let qrRenderer: any QrCodeRenderer
  @ObservationIgnored private let socketHold: any SocketHold
  @ObservationIgnored private let workHold: BackupWorkHold
  @ObservationIgnored private let clock: any Clock<Duration>

  @ObservationIgnored private var sender: (any TransferSender)?
  @ObservationIgnored private var sessionJob: Task<Void, Never>?
  @ObservationIgnored private var countdownJob: Task<Void, Never>?
  @ObservationIgnored private var stateJob: Task<Void, Never>?

  /// The socket is held down; lifted on every way out before the acknowledgement.
  @ObservationIgnored private var socketHeld = false

  /// The app lock is held off by this transfer (`BackupWorkHold`).
  @ObservationIgnored private var workHeld = false

  /// The screen has shown the failure the transfer ended in.
  @ObservationIgnored private var outcomeSeen = false

  public init(
    sessions: any TransferSessions,
    sendArchive: SendTransferArchiveUseCase,
    retireDevice: RetireDeviceUseCase,
    qrRenderer: any QrCodeRenderer,
    socketHold: any SocketHold,
    workHold: BackupWorkHold,
    clock: any Clock<Duration> = ContinuousClock(),
    globalErrorHandler: (any ErrorHandler)? = nil
  ) {
    self.sessions = sessions
    self.sendArchive = sendArchive
    self.retireDevice = retireDevice
    self.qrRenderer = qrRenderer
    self.socketHold = socketHold
    self.workHold = workHold
    self.clock = clock
    super.init(logCategory: .backup, globalErrorHandler: globalErrorHandler)
  }

  /// Whether there is anything to show a user who comes back: a running transfer, or a failure
  /// nobody has seen.
  public var hasStateToShow: Bool { state.phase != .explainer }

  /// The user passed the PIN prompt in front of the start: the transfer begins. `closeOpenWhistles`
  /// is the one of the session the user is in.
  public func start(closeOpenWhistles: CloseOpenWhistlesUseCase) {
    guard case .explainer = state.phase else { return }
    setPhase(.starting)
    acquireWorkHold()
    let session = sessions.newSender()
    sender = session
    sessionJob = launchWithErrorHandling { [self] in
      do {
        let qr = try await session.open()
        try Task.checkCancellation()
        setPhase(.showingQr(qr: renderQr(qr), secondsLeft: TransferTiming.qrTtlSeconds))
        startCountdown()
        observe(session)
        try await runTransfer(session, closeOpenWhistles)
      } catch let cancellation as CancellationError {
        throw cancellation
      } catch let exception as DeviceTransferException {
        fail(.transfer(exception.failure), session)
      } catch {
        log.warning("Transfer failed: \(errorTypeName(error))")
        fail(.transfer(.io), session)
      }
    }
  }

  /// The user typed `digits`, the six the new phone shows. A match goes on; a miss counts, and the
  /// session ends after the third.
  public func enterDigits(_ digits: String) {
    guard let session = sender, case .enterDigits(let wrong) = state.phase else { return }
    if !session.confirmSas(KotlinText.trim(digits)) {
      // The third miss ends the session: its failed state arrives through `observe(_:)`.
      setPhase(.enterDigits(wrongEntries: wrong + 1))
    }
  }

  /// The user says the digits differ, or leaves: the session ends and the phone stays as it is.
  public func cancel() {
    switch state.phase {
    case .erasing, .closingWhistles, .done: return
    case .enterDigits: sender?.rejectSas()
    default: break
    }
    sender?.cancel()
    stopWork()
    releaseHolds()
    sender = nil
    setPhase(.explainer)
  }

  /// After a failure: back to the explainer for a fresh session.
  public func tryAgain() {
    if case .failed = state.phase {
      sender = nil
      outcomeSeen = false
      setPhase(.explainer)
    }
  }

  /// After the new phone has the account but erasing failed: try the erase again.
  public func retryErase() {
    guard case .failed(.retireFailed) = state.phase else { return }
    sessionJob = launchWithErrorHandling { [self] in await retire() }
  }

  /// Ends a running transfer before the data it reads is erased, and returns once it has stopped:
  /// a logout, a wipe or a duress PIN. The socket stays down, as the erase follows. The erase of
  /// the transfer itself (`.erasing`, `.done`) is the caller, so it is left alone.
  public func stopForErase() async {
    switch state.phase {
    case .erasing, .done, .explainer: return
    default: break
    }
    let running = sessionJob
    sender?.cancel()
    stopWork()
    releaseHolds(reconnect: false)
    sender = nil
    setPhase(.explainer)
    await running?.value
  }

  /// The screen showed the user how the transfer ended.
  public func markSeen() {
    if case .failed = state.phase { outcomeSeen = true }
  }

  /// The screen is gone. A failure the user has seen is cleared, so the screen opens on the
  /// explainer next time; one they have not (the lock cleared the screen first) stays for the next
  /// visit, and so does a failed erase, which the user still has to finish. A finished erase is
  /// cleared too: the phone is on Welcome and the next account starts a fresh transfer. A running
  /// transfer is never touched.
  public func screenGone() {
    switch state.phase {
    case .done: setPhase(.explainer)
    case .failed(.retireFailed): break
    case .failed where outcomeSeen: tryAgain()
    default: break
    }
  }

  private func renderQr(_ text: String) -> CGImage? {
    do {
      return try qrRenderer.render(content: text, sizePixels: Self.qrSizePixels)
    } catch {
      log.warning("QR not rendered: \(errorTypeName(error))")
      return nil
    }
  }

  private func observe(_ session: any TransferSender) {
    stateJob?.cancel()
    stateJob = launchWithErrorHandling { [self] in
      for await transferState in session.observeState() {
        switch transferState {
        case .paired:
          countdownJob?.cancel()
          if case .showingQr = state.phase { setPhase(.enterDigits(wrongEntries: 0)) }
        case .streaming(let bytes):
          switch state.phase {
          case .sending, .enterDigits: setPhase(.sending(bytes: bytes))
          default: break
          }
        case .failed(let reason):
          if state.phase.isBusy, state.phase != .erasing {
            fail(.transfer(reason), session)
          }
        default:
          break
        }
      }
    }
  }

  private func runTransfer(
    _ session: any TransferSender, _ closeOpenWhistles: CloseOpenWhistlesUseCase
  ) async throws {
    let link = try await session.awaitChannel()
    defer { link.key.wipe() }
    // The digits matched. The whistles go first, while the socket still works, then the socket is
    // held down for the whole stream.
    setPhase(.closingWhistles)
    try await closeOpenWhistles()
    // A failure while the whistles closed has stopped this job and released nothing, as nothing
    // was held: the hold below would never be lifted
    try Task.checkCancellation()
    socketHeld = true
    await socketHold.holdDown()
    // A failure while the hold was being set released the socket first, and the hold that landed
    // after it would keep the socket down for good.
    if !socketHeld {
      socketHold.release(reconnect: true)
      throw CancellationError()
    }
    try Task.checkCancellation()
    setPhase(.sending(bytes: 0))
    let result = await sendArchive(
      output: link.stream, key: link.key,
      progress: { [weak self] progress in
        Task { @MainActor in self?.progressed(progress.bytes) }
      })
    // A cancelled session fails the archive: its own failure has been set.
    try Task.checkCancellation()
    if case .failed = result {
      fail(.archive, session)
      return
    }
    setPhase(.waitingForNewPhone)
    if await !session.awaitImported(timeout: TransferTiming.importAck) {
      try Task.checkCancellation()
      // No acknowledgement: this phone stays exactly as it is.
      fail(.noAcknowledgement, session)
      return
    }
    try Task.checkCancellation()
    // Only now is the account safely on the other phone. The socket stays held through the erase:
    // this phone never talks to the mediator again with this account.
    socketHeld = false
    await retire()
  }

  private func retire() async {
    // The transfer is over: the session's state is not for the screen from here on.
    stateJob?.cancel()
    setPhase(.erasing)
    do {
      try await retireDevice()
      releaseHoldsAfterErase()
      setPhase(.done)
    } catch is CancellationError {
      // The erase runs on in its own task; nothing to show.
    } catch {
      log.warning("Retire failed: \(errorTypeName(error))")
      setPhase(.failed(.retireFailed))
    }
  }

  private func progressed(_ bytes: Int64) {
    if case .sending(let before) = state.phase, bytes > before {
      state.phase = .sending(bytes: bytes)
    }
  }

  private func fail(_ failure: SendTransferFailure, _ session: any TransferSender) {
    // A failure after the acknowledgement is not one of the transfer.
    switch state.phase {
    case .failed, .done: return
    default: break
    }
    // A session the user cancelled, or replaced, ends with its own failure (the channel's one-shot
    // completes with `.cancelled` before the job is cancelled): the screen has moved on.
    guard sender === session else { return }
    stopWork()
    session.cancel()
    releaseHolds()
    setPhase(.failed(failure))
  }

  private func startCountdown() {
    countdownJob?.cancel()
    countdownJob = launchWithErrorHandling { [self] in
      var left = TransferTiming.qrTtlSeconds
      while left > 0 {
        try await clock.sleep(for: .seconds(1))
        left -= 1
        if case .showingQr(let qr, _) = state.phase {
          state.phase = .showingQr(qr: qr, secondsLeft: left)
        }
      }
    }
  }

  private func acquireWorkHold() {
    if !workHeld {
      workHeld = true
      workHold.acquire()
    }
  }

  /// Before the acknowledgement: this phone stays, so its socket comes back and the lock may run.
  private func releaseHolds(reconnect: Bool = true) {
    if socketHeld {
      socketHeld = false
      socketHold.release(reconnect: reconnect)
    }
    if workHeld {
      workHeld = false
      workHold.release()
    }
  }

  /// After the erase: the process goes on, in the container's singletons, so the holds this
  /// transfer took must not outlive the account. The socket is lifted without a dial, as nothing
  /// is left to authenticate with; a new account on this phone connects by itself, and the lock
  /// observer reads an idle work hold.
  private func releaseHoldsAfterErase() {
    socketHold.release(reconnect: false)
    if workHeld {
      workHeld = false
      workHold.release()
    }
  }

  private func stopWork() {
    countdownJob?.cancel()
    stateJob?.cancel()
    // The session job is the caller of `fail(_:_:)` on some paths; cancelling it there is harmless.
    sessionJob?.cancel()
  }

  private func setPhase(_ phase: SendTransferPhase) {
    state = SendTransferUiState(phase: phase)
  }
}
