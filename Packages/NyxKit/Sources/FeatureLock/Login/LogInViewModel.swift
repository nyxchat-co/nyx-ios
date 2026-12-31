import LocalAuthentication
import NyxDesignSystem
import NyxDomain
import NyxL10n
import Observation
import UIKit

/// What the login screen shows: nyx-android's `LogInUiState`. It keeps how many digits are typed,
/// never the digits. It holds no name and no avatar: the screen is drawn before the PIN opens the
/// vault.
public struct LogInUiState: Sendable, Hashable, CustomStringConvertible,
  CustomDebugStringConvertible
{
  public var isLoading: Bool
  public var biometricsEnabled: Bool
  public var showPinInput: Bool
  /// How many digits are typed; the digits stay in the screen.
  public var pinLength: Int
  public var showError: Bool
  public var errorMessage: String
  /// True once the session is open: the screen goes to the chat list.
  public var loginSuccess: Bool
  public var isLockedOut: Bool
  public var lockoutMessage: String
  /// The time left of the lockout, as the lockout modal says it.
  public var lockoutTimeOnly: String
  public var remainingAttempts: Int
  public var showWrongPinModal: Bool
  /// True when the screen should clear the digits it holds.
  public var shouldResetPin: Bool
  /// This build cannot read the chats on the phone, and the person is asked to update.
  public var chatsUnreadable: Bool
  /// The database with the chats is damaged, found at this PIN or in the session it opened.
  public var chatsDamaged: Bool
  /// The sensor the PIN pad's biometric key unlocks with; nil while the pad has no such key:
  /// biometrics are off, or the vault has no biometric block.
  public var offeredBiometry: DeviceBiometry?

  public init(
    isLoading: Bool = true,
    biometricsEnabled: Bool = false,
    showPinInput: Bool = false,
    pinLength: Int = 0,
    showError: Bool = false,
    errorMessage: String = "",
    loginSuccess: Bool = false,
    isLockedOut: Bool = false,
    lockoutMessage: String = "",
    lockoutTimeOnly: String = "",
    remainingAttempts: Int = FeatureConstants.maxPinAttempts,
    showWrongPinModal: Bool = false,
    shouldResetPin: Bool = false,
    chatsUnreadable: Bool = false,
    chatsDamaged: Bool = false,
    offeredBiometry: DeviceBiometry? = nil
  ) {
    self.isLoading = isLoading
    self.biometricsEnabled = biometricsEnabled
    self.showPinInput = showPinInput
    self.pinLength = pinLength
    self.showError = showError
    self.errorMessage = errorMessage
    self.loginSuccess = loginSuccess
    self.isLockedOut = isLockedOut
    self.lockoutMessage = lockoutMessage
    self.lockoutTimeOnly = lockoutTimeOnly
    self.remainingAttempts = remainingAttempts
    self.showWrongPinModal = showWrongPinModal
    self.shouldResetPin = shouldResetPin
    self.chatsUnreadable = chatsUnreadable
    self.chatsDamaged = chatsDamaged
    self.offeredBiometry = offeredBiometry
  }

  public var description: String {
    "LogInUiState(isLoading: \(isLoading), biometricsEnabled: \(biometricsEnabled), "
      + "showPinInput: \(showPinInput), pinLength: \(pinLength), showError: \(showError), "
      + "loginSuccess: \(loginSuccess), isLockedOut: \(isLockedOut), remainingAttempts: \(remainingAttempts), "
      + "showWrongPinModal: \(showWrongPinModal), shouldResetPin: \(shouldResetPin), "
      + "chatsUnreadable: \(chatsUnreadable), chatsDamaged: \(chatsDamaged), "
      + "offersBiometry: \(offeredBiometry != nil))"
  }

  public var debugDescription: String { description }
}

/// The login screen's logic: nyx-android's `ui/login/LogInViewModel.kt`. The PIN, the lockout and
/// its countdown, and biometric unlock.
///
/// - The PIN's digits stay in the screen, which hands each new entry to `onPinChange(_:)`; the
///   sixth digit checks it (`ValidatePinUseCase`). A wrong PIN says how many attempts are left, and
///   the last one raises the warning modal instead; the attempt that starts a lockout raises the
///   lockout modal, whose button closes it and leaves the lockout line on the screen.
/// - A lockout, read at the start (`start()`) or met by a PIN, counts down once a second: each tick
///   reads the attempts again, and in the lockout's last second ends it
///   (`ClearExpiredLockoutUseCase`) and clears the screen for the next PIN. A tick that fails is
///   retried on the next one. While locked out, the biometric prompt is refused and the PIN pad is
///   hidden: Android's screen makes both unreachable behind the lockout modal, which ends the
///   process; here the screen itself leaves them out.
/// - Biometric unlock (`BiometricVault`): with biometrics on and a biometric block in the vault,
///   the system prompt opens by itself once per visit to this screen (not during a lockout). The
///   fingerprint button and the PIN pad's biometric key open it again. A prompt never comes over
///   digits being typed or checked, nor once this pad has opened the session. One nobody tapped
///   for comes only for the pad in front (`LoginPads`), with no PIN under way on either pad, no
///   modal up and no session open or parked. One the system refuses for now is asked for once
///   more, quietly, a moment after the app is active; typing, a tap, a lockout, another prompt,
///   the app being left and the pad going drop that, and a pad that was left has it again. A
///   refused tap says so on the PIN pad. Biometrics on with no block yet, which a change of the
///   enrolled biometrics leaves, get one enrolment after the PIN login
///   (`BiometricVault.enrol()`). A block the system invalidated turns biometrics off, removes the
///   block and says so on the PIN pad; one that cannot be enrolled turns them off.
/// - Either login is one step with the start of the session
///   (`AuthenticationStateManager.unlockAndStartSession`), so the close of a lock cannot zero the
///   keys between the unlock and the session, and `loginSuccess` turns true only once the session
///   and the key gate are open, even while the close of a lock holds the start up. `loginSuccess` is a one-shot
///   event: the screen consumes it (`onLoginSuccessHandled()`) as it navigates, and drops one left
///   from an earlier login as it appears (`onScreenAppeared()`), since iOS may hand a later lock
///   the same view model where Android builds a new one.
///
/// A device with no readable profile (the setup flag is lost while the key vault is committed) still
/// shows the PIN pad; the PIN that opens the vault writes the flag again (`RepairSetupFlagUseCase`).
///
/// Nothing runs as the view model is made: the screen calls `onScreenAppeared()` as it appears,
/// which runs `start()` and `loadUserData()`, Android's `init` and the screen's `LaunchedEffect`. Android launches each
/// job on `Dispatchers.Main.immediate`, which runs it up to its first suspension inside the call
/// that started it; a `Task` starts a main-actor turn later, so the part of a job before its first
/// wait (the countdown's guard, the biometric prompt's flag) runs here before the job is launched.
@MainActor
@Observable
public final class LogInViewModel: BaseViewModel {
  public private(set) var state = LogInUiState()

  private let getLockScreenProfileUseCase: any NoParamsUseCase<GetLockScreenProfileUseCase.Result>
  private let validatePinUseCase: any UseCase<ValidatePinUseCase.Params, ValidatePinUseCase.Result>
  private let getPinAttemptInfoUseCase: GetPinAttemptInfoUseCase
  private let clearExpiredLockoutUseCase: any NoParamsUseCase<Void>
  private let setBiometricsEnabledUseCase:
    any UseCase<SetBiometricsEnabledUseCase.Params, SetBiometricsEnabledUseCase.Result>
  private let biometricVault: any BiometricVault
  private let authStateManager: AuthenticationStateManager
  private let recoverInterruptedRestore: RecoverInterruptedRestoreUseCase
  private let repairSetupFlag: any NoParamsUseCase<Void>
  private let isJoinPending: @Sendable () async -> Bool
  private let clock: any Clock<Duration>
  private let usesFaceID: @Sendable () -> Bool
  private let untilAppIsActive: @MainActor () async -> Void
  private let isAppActive: @MainActor () -> Bool
  let pads: LoginPads
  /// The call's pad, which lies over the login's.
  let isOverCall: Bool
  let onUnlocked: @MainActor () -> Void

  @ObservationIgnored private var isObservingPinAttempts = false
  @ObservationIgnored private var isCountdownRunning = false

  /// Every check counts an attempt, so a second tap of Continue (or the keyboard's Done key after
  /// it) during the Argon2 check must not burn a second attempt for the one PIN typed. Set before
  /// the check is launched, so a second call in the same turn is turned away too.
  @ObservationIgnored private var isValidating = false

  /// The prompt opens by itself once per visit to this screen. Cancelling it leaves the
  /// fingerprint button to open it again, and a reload must not reopen it uninvited.
  @ObservationIgnored private var biometricPromptOffered = false

  /// Biometrics are on but the vault has no biometric block: the PIN login that follows enrols
  /// one, exactly once.
  @ObservationIgnored private var biometricEnrolDue = false

  /// No profile could be read although the login was reached: the setup flag is lost while the key
  /// vault is committed. The PIN that opens the vault writes the flag again.
  @ObservationIgnored private var setupFlagLost = false

  /// Counted up as a PIN pad goes, so that a check which ends afterwards opens nothing.
  @ObservationIgnored private var padsGone = 0
  /// The pad a check found gone once its unlock had succeeded.
  @ObservationIgnored private var droppedPad: Int?
  /// The pad whose biometric prompt is up or whose unlock is running.
  @ObservationIgnored private var promptPad: Int?
  /// The prompt that is up, which goes with its pad.
  @ObservationIgnored private var prompt: Task<BiometricUnlockPreparation, Never>?
  /// Nobody tapped for that prompt, so another pad that comes in front takes it down.
  @ObservationIgnored private var isPromptByItself = false
  /// A second prompt beside the one of the pad on screen would take both down.
  private var isPromptUnderWay: Bool { promptPad == padsGone }
  /// The pad whose biometric grant is being used: what is typed on it meanwhile is not checked.
  @ObservationIgnored private var unlockingPad: Int?
  /// The pad that opened the session: no prompt comes for it any more.
  @ObservationIgnored private var loggedInPad: Int?
  /// Digits are typed or being checked, or the session is open.
  private var isPinUnderWay: Bool {
    state.pinLength > 0 || isValidating || loggedInPad == padsGone
  }
  /// Open, or parked and about to be resumed.
  private var isSessionHeld: Bool {
    authStateManager.isParked || (authStateManager.isAuthenticated && !authStateManager.isLocked)
  }
  /// Whether a prompt that nobody tapped for may come.
  private var mayRaiseByItself: Bool {
    pads.isInFront(self) && !pads.isPinUnderWay && !isSessionHeld && !state.isLockedOut
      && !(state.showWrongPinModal || state.chatsUnreadable || state.chatsDamaged)
  }

  /// The biometric key was tapped while a prompt the screen raised by itself was on its way, so
  /// a refusal of that prompt answers the tap.
  @ObservationIgnored private var isTapWaiting = false
  /// The one more prompt after a passing refusal, while it waits.
  @ObservationIgnored private var secondTry: Task<Void, Never>?
  @ObservationIgnored private var isSecondTrySpent = false
  /// The last prompt the screen raised by itself was refused for now, so a pad that was left has
  /// its one more prompt again.
  @ObservationIgnored private var isRefusedForNow = false

  /// `clock` times the lockout countdown and the wait before the second prompt, which starts once
  /// `untilAppIsActive` returns. `usesFaceID` tells whether the device's biometry is Face ID, which
  /// picks the pad's key and the wording of the message after a failed biometric unlock.
  /// `onUnlocked` runs with every `loginSuccess`, for a screen that can go before it sees one.
  public init(
    getLockScreenProfileUseCase: any NoParamsUseCase<GetLockScreenProfileUseCase.Result>,
    validatePinUseCase: any UseCase<ValidatePinUseCase.Params, ValidatePinUseCase.Result>,
    getPinAttemptInfoUseCase: GetPinAttemptInfoUseCase,
    clearExpiredLockoutUseCase: any NoParamsUseCase<Void>,
    setBiometricsEnabledUseCase: any UseCase<
      SetBiometricsEnabledUseCase.Params, SetBiometricsEnabledUseCase.Result
    >,
    biometricVault: any BiometricVault,
    authStateManager: AuthenticationStateManager,
    recoverInterruptedRestore: RecoverInterruptedRestoreUseCase,
    repairSetupFlag: any NoParamsUseCase<Void>,
    isJoinPending: @escaping @Sendable () async -> Bool,
    pads: LoginPads,
    isOverCall: Bool,
    globalErrorHandler: (any ErrorHandler)? = nil,
    clock: any Clock<Duration> = ContinuousClock(),
    usesFaceID: @escaping @Sendable () -> Bool = LogInViewModel.deviceUsesFaceID,
    untilAppIsActive: @escaping @MainActor () async -> Void = LogInViewModel.untilActive,
    isAppActive: @escaping @MainActor () -> Bool = {
      UIApplication.shared.applicationState == .active
    },
    onUnlocked: @escaping @MainActor () -> Void = {}
  ) {
    self.getLockScreenProfileUseCase = getLockScreenProfileUseCase
    self.validatePinUseCase = validatePinUseCase
    self.getPinAttemptInfoUseCase = getPinAttemptInfoUseCase
    self.clearExpiredLockoutUseCase = clearExpiredLockoutUseCase
    self.setBiometricsEnabledUseCase = setBiometricsEnabledUseCase
    self.biometricVault = biometricVault
    self.authStateManager = authStateManager
    self.recoverInterruptedRestore = recoverInterruptedRestore
    self.repairSetupFlag = repairSetupFlag
    self.isJoinPending = isJoinPending
    self.clock = clock
    self.usesFaceID = usesFaceID
    self.untilAppIsActive = untilAppIsActive
    self.isAppActive = isAppActive
    self.pads = pads
    self.isOverCall = isOverCall
    self.onUnlocked = onUnlocked
    super.init(logCategory: .lock, globalErrorHandler: globalErrorHandler)
  }

  /// Whether the device's biometry is Face ID.
  nonisolated public static func deviceUsesFaceID() -> Bool {
    let context = LAContext()
    var error: NSError?
    _ = context.canEvaluatePolicy(.deviceOwnerAuthenticationWithBiometrics, error: &error)
    return context.biometryType == .faceID
  }

  /// Returns once the app is active, at once when it is.
  public static func untilActive() async {
    let activations = NotificationCenter.default.notifications(
      named: UIApplication.didBecomeActiveNotification
    ).map { _ in () }
    if UIApplication.shared.applicationState == .active { return }
    for await _ in activations { return }
  }

  /// The lockout's time left as the screen says it: nothing for a second or less, then seconds
  /// under a minute, whole minutes under an hour, whole hours above. Android's
  /// `formatLockoutTime`.
  static func formatLockoutTime(_ seconds: Int64) -> String {
    if seconds <= 1 { return "" }
    if seconds < 60 { return L10n.plural(.lockoutSeconds, count: Int(seconds)) }
    if seconds < 3_600 { return L10n.plural(.lockoutMinutes, count: Int(seconds / 60)) }
    return L10n.plural(.lockoutHours, count: Int(seconds / 3_600))
  }

  /// The line under the greeting while locked out.
  static func lockoutMessage(_ timeFormatted: String) -> String {
    L10n.string(.loginLockoutMessage, timeFormatted)
  }

  /// Starts following the PIN attempts, once: Android's `init`, which runs
  /// `observePinAttempts()`. A lockout already running starts the countdown and shows the screen's
  /// lockout line; unlike Android's, it raises no modal, which the attempt that starts a lockout
  /// raised once already: an iOS app cannot exit on the modal's button, so opening the app again
  /// would only show it over the same lockout.
  ///
  /// The stream ends with an error when the stored attempts cannot be read; the error is kept as
  /// `error`, the screen keeps what it shows, and the next `start()` follows them again. The PIN
  /// check refuses a PIN during a lockout whatever the screen shows.
  public func start() {
    guard !isObservingPinAttempts else { return }
    isObservingPinAttempts = true
    launchWithErrorHandling { [self] in
      do {
        for try await info in getPinAttemptInfoUseCase() {
          let timeFormatted = Self.formatLockoutTime(info.remainingLockoutSeconds)
          state.isLockedOut = info.isLockedOut
          state.lockoutMessage = info.isLockedOut ? Self.lockoutMessage(timeFormatted) : ""
          state.lockoutTimeOnly = timeFormatted
          state.remainingAttempts = info.remainingAttempts

          if info.isLockedOut {
            startLockoutCountdown()
          }
        }
      } catch {
        isObservingPinAttempts = false
        throw error
      }
    }
  }

  /// Counts the lockout down once a second until its last second, then ends it and clears the
  /// screen for the next PIN. One countdown runs at a time.
  ///
  /// A tick that fails, because the attempts cannot be read or the lockout not ended, keeps its
  /// error as `error` (the first failure in a row only, without a banner) and the countdown goes
  /// on: the next tick reads the attempts again and retries the end, so the screen, which a
  /// lockout leaves with an undismissable modal, never stays locked out for good. Android's
  /// countdown runs outside `launchWithErrorHandling`, so there such a failure ends the process
  /// and the next start opens on the login screen again; a Swift task that throws just ends.
  private func startLockoutCountdown() {
    if isCountdownRunning { return }

    isCountdownRunning = true
    launchWithErrorHandling { [self] in
      defer { isCountdownRunning = false }
      var lastTickFailed = false
      while state.isLockedOut {
        do {
          if try await lockoutCountdownTick() { break }
          lastTickFailed = false
        } catch let cancellation as CancellationError {
          throw cancellation
        } catch {
          if !lastTickFailed { handleError(error, showGlobalBanner: false) }
          lastTickFailed = true
        }

        try await clock.sleep(for: FeatureConstants.countdownInterval)
      }
    }
  }

  /// One second of the countdown: reads the attempts and either shows the time left or, in the
  /// lockout's last second, ends it and clears the screen for the next PIN.
  ///
  /// - Returns: true once the lockout is ended.
  private func lockoutCountdownTick() async throws -> Bool {
    let info = try await firstPinAttemptInfo()

    // Over, or down to its last second, which the screen would show as nothing: end it and
    // clear the screen for the next PIN.
    if !info.isLockedOut || info.remainingLockoutSeconds <= 1 {
      try await clearExpiredLockoutUseCase()
      state.isLockedOut = false
      state.lockoutMessage = ""
      state.lockoutTimeOnly = ""
      state.showError = false
      state.errorMessage = ""
      state.showWrongPinModal = false
      state.pinLength = 0
      state.shouldResetPin = true
      state.remainingAttempts = FeatureConstants.maxPinAttempts
      return true
    }

    let timeFormatted = Self.formatLockoutTime(info.remainingLockoutSeconds)
    state.lockoutMessage = Self.lockoutMessage(timeFormatted)
    state.lockoutTimeOnly = timeFormatted
    return false
  }

  /// The screen appeared: a `loginSuccess` left from an earlier login of this view model is
  /// dropped, so a reused view model never skips the PIN, then `start()` and `loadUserData()` run.
  public func onScreenAppeared() {
    state.loginSuccess = false
    biometricPromptOffered = false
    loggedInPad = nil
    forgetRefusals()
    start()
    loadUserData()
  }

  /// The screen has navigated on `loginSuccess`: the event is consumed, so it is acted on once.
  public func onLoginSuccessHandled() {
    state.loginSuccess = false
  }

  /// Loads whether there is a user and whether biometrics unlock the app, which picks the layout,
  /// and offers the biometric login (`prepareBiometricLogin()`). The name and the avatar are not
  /// read onto the screen: they are in the database, which only the PIN opens. With no user, or
  /// one that cannot be read, the screen asks for the PIN, and a failure raises no banner.
  ///
  /// While the session is parked (`AuthenticationStateManager.isParked`) the screen shows the
  /// spinner and nothing else: the return to the foreground resumes the session and puts the
  /// screens back, or gives the ticket up, and only then does the screen load.
  public func loadUserData() {
    pads.show(self)
    let pad = padsGone
    launchWithErrorHandling { [self] in
      if try await waitWhileParked() { return }
      do {
        switch try await getLockScreenProfileUseCase() {
        case .success(let profile):
          // The spinner stays while the vault is asked, so the PIN pad does not flash
          state.isLoading = profile.biometricsEnabled
          state.biometricsEnabled = profile.biometricsEnabled
          state.showPinInput = true
          if profile.biometricsEnabled {
            await prepareBiometricLogin(pad: pad)
          } else {
            state.offeredBiometry = nil
          }
        case .noUser:
          setupFlagLost = true
          showEmptyUser()
        }
      } catch let cancellation as CancellationError {
        throw cancellation
      } catch {
        showEmptyUser()
        // The PIN pad works without the profile, so there is nothing to tell
        handleError(error, showGlobalBanner: false)
      }
    }
  }

  /// Offers the biometric login when the vault has a biometric block: the fingerprint screen
  /// shows, and the prompt opens by itself once per visit, never during a lockout. Without a block
  /// the PIN pad stays and the PIN login enrols one (`biometricEnrolDue`). A PIN under way keeps
  /// its pad, and no prompt comes over it.
  private func prepareBiometricLogin(pad: Int) async {
    guard await biometricVault.hasBlock() else {
      biometricEnrolDue = true
      state.offeredBiometry = nil
      state.isLoading = false
      return
    }
    state.offeredBiometry = usesFaceID() ? .faceID : .touchID
    state.isLoading = false
    if !isPinUnderWay { state.showPinInput = false }
    if biometricPromptOffered { return }
    // Read from the attempts themselves: the observed lockout may not have arrived yet, and a
    // biometric unlock ends a lockout. Attempts that cannot be read count as locked out.
    let lockedOut = (try? await firstPinAttemptInfo().isLockedOut) ?? true
    // No prompt for a pad that has gone, none beside another and none that may not come by itself;
    // the offer is not spent then
    if lockedOut || isPromptUnderWay || pad != padsGone || !mayRaiseByItself { return }
    promptPad = pad
    await authenticateWithBiometrics(pad: pad, byItself: true)
  }

  /// Shows the spinner, with no PIN pad and no prompt, until the session is no longer parked.
  ///
  /// - Returns: true when the session resumed: the app puts the screens back, and this screen has
  ///   nothing left to do. A session still authenticated under a lock, whose close a backup or a
  ///   call holds back, did not resume.
  private func waitWhileParked() async throws -> Bool {
    guard authStateManager.isParked else { return false }
    state.isLoading = true
    state.showPinInput = false
    // The pad goes, and its digits with it
    state.pinLength = 0
    for await parked in authStateManager.observeIsParked() where !parked { break }
    try Task.checkCancellation()
    return authStateManager.isAuthenticated && !authStateManager.isLocked
  }

  /// Shows the system prompt and, once it accepts a biometric, opens the session with the keys
  /// the vault reads (`BiometricVault.unlock(_:)`), in one step with the session start.
  /// `byItself` is a prompt nobody tapped for, whose refusal says nothing.
  private func authenticateWithBiometrics(pad: Int, byItself: Bool) async {
    defer {
      if promptPad == pad {
        promptPad = nil
        isTapWaiting = false
      }
    }
    // The pad can go, a PIN get under way and another pad come in front before its prompt is up
    if pad != padsGone || isPinUnderWay { return }
    if byItself && !isTapWaiting && !mayRaiseByItself { return }
    isPromptByItself = byItself
    // A prompt that is shown is the visit's offer, whoever asked for it
    biometricPromptOffered = true
    isRefusedForNow = false
    do {
      let vault = biometricVault
      let reason = DeviceBiometry.currentText(
        named: .biometricsPromptReasonDevice, generic: .biometricsPromptSubtitle)
      let cancelTitle = L10n.string(.biometricsPromptCancel)
      let asked = Task { await vault.prepareUnlock(reason: reason, cancelTitle: cancelTitle) }
      prompt = asked
      let preparation = await asked.value
      // The task holds the grant of a prompt that passed
      if prompt == asked { prompt = nil }
      // Nothing of a gone pad's prompt reaches the next one
      if pad != padsGone { return }
      switch preparation {
      case .ready(let grant):
        if isValidating || loggedInPad == pad { return }
        unlockingPad = pad
        defer { if unlockingPad == pad { unlockingPad = nil } }
        let result = try await authStateManager.unlockAndStartSession(
          unlock: { await vault.unlock(grant) },
          opened: { $0 == .success },
          wanted: { [self] in isStillThere(pad) })
        if droppedPad == pad { return }
        switch result {
        case .success:
          if authStateManager.isLocked { return closedAsItStarted() }
          _ = try await recoverUnlessJoining()
          succeed()
        case .invalidated: try await onBiometricInvalidated()
        case .error: showBiometricFailure()
        }
      case .invalidated: try await onBiometricInvalidated()
      case .unavailable(let mayPass):
        state.showPinInput = true
        if byItself && !isTapWaiting {
          isRefusedForNow = mayPass
          if mayPass { tryAgainLater(pad: pad) }
        } else if !isPinUnderWay {
          showBiometricFailure()
        }
      case .cancelled: break
      }
    } catch let cancellation as CancellationError {
      _ = cancellation
    } catch is ChatsUnreadableError {
      showChatsUnreadable()
    } catch is ChatsDamagedError {
      showChatsDamaged()
    } catch {
      state.showPinInput = true
      handleError(error)
    }
  }

  /// Asks once more for a prompt that was refused for now: a moment after the app is active, and
  /// only if the pad is still waiting for one then.
  private func tryAgainLater(pad: Int) {
    if isSecondTrySpent { return }
    isSecondTrySpent = true
    secondTry = launchWithErrorHandling { [self] in
      var lockedOut: Bool
      var isPrompting: Bool
      repeat {
        await untilAppIsActive()
        try Task.checkCancellation()
        try await clock.sleep(for: FeatureConstants.biometricSecondTryDelay)
        lockedOut = (try? await firstPinAttemptInfo().isLockedOut) ?? true
        isPrompting = await biometricVault.isPrompting()
        try Task.checkCancellation()
        // An app that is away as the wait ends is waited for again, and the try is not spent
      } while !isAppActive()
      if lockedOut || isPrompting || isPromptUnderWay || isPinUnderWay
        || state.offeredBiometry == nil || pad != padsGone || !mayRaiseByItself
      {
        return
      }
      // A job of its own: what drops a waiting try never cancels an unlock under way
      raisePrompt(pad: pad, byItself: true)
    }
  }

  private func dropSecondTry() {
    secondTry?.cancel()
    secondTry = nil
  }

  /// A new visit of the pad, or the end of one: nothing of an earlier refusal is left.
  private func forgetRefusals() {
    dropSecondTry()
    isSecondTrySpent = false
    isRefusedForNow = false
  }

  private func raisePrompt(pad: Int, byItself: Bool) {
    // Set before the job starts, so that a second tap in the same frame is turned away too
    promptPad = pad
    launchWithErrorHandling { [self] in
      await authenticateWithBiometrics(pad: pad, byItself: byItself)
    }
  }

  /// The app is on screen again, and so is this pad.
  public func onAppReturned() {
    pads.show(self)
  }

  /// A prompt that nobody tapped for comes down.
  func takeDownOwnPrompt() {
    if isPromptByItself && !isTapWaiting { prompt?.cancel() }
  }

  /// Digits are typed on this pad while it is up, or a PIN or a biometric unlock of it runs.
  func holdsAPin(isShown: Bool) -> Bool {
    isValidating || unlockingPad != nil || (isShown && state.pinLength > 0)
  }

  /// The app went to the background: every pad leaves the front, a waiting second prompt is
  /// dropped, and a pad whose prompt was refused for now has one again once the app is back.
  public func onAppLeft() {
    pads.hideAll()
    dropSecondTry()
    isSecondTrySpent = false
    if isRefusedForNow { tryAgainLater(pad: padsGone) }
  }

  /// The PIN was right and the database stays closed: the pad is emptied, and the modal offers the
  /// update.
  private func showChatsUnreadable() {
    state.showPinInput = true
    state.pinLength = 0
    state.shouldResetPin = true
    state.chatsUnreadable = true
  }

  public func onChatsUnreadableDismissed() {
    state.chatsUnreadable = false
  }

  /// The PIN was right and the file stays as it is: the pad is emptied, and the modal says the
  /// chats could not be read.
  private func showChatsDamaged() {
    state.showPinInput = true
    state.pinLength = 0
    state.shouldResetPin = true
    state.loginSuccess = false
    state.chatsDamaged = true
  }

  public func onChatsDamagedDismissed() {
    state.chatsDamaged = false
  }

  /// The gate is open: an interrupted restore's leftovers go before the chat list shows. What a
  /// join filed is the join's to undo, and it may still be running. True when one is pending.
  private func recoverUnlessJoining() async throws -> Bool {
    if await isJoinPending() { return true }
    try await recoverInterruptedRestore()
    return false
  }

  private func succeed() {
    loggedInPad = padsGone
    state.loginSuccess = true
    onUnlocked()
  }

  /// The unlock failed after the user passed the prompt: the PIN pad says so. Biometrics stay on
  /// and the block stays.
  private func showBiometricFailure() {
    state.showPinInput = true
    state.showError = true
    state.errorMessage = L10n.string(usesFaceID() ? .faceIdFailedUsePin : .biometricFailedUsePin)
  }

  /// The biometric block is gone: biometrics go off, the block goes, and the PIN pad says why.
  private func onBiometricInvalidated() async throws {
    // The key is gone, so the pad's key for it goes at once
    state.offeredBiometry = nil
    // A task of its own, so that what cancels this job does not leave the turning off half done
    try await Task { [setBiometricsEnabledUseCase, biometricVault] in
      _ = try await setBiometricsEnabledUseCase(.init(enabled: false))
      try await biometricVault.removeBlock()
    }.value
    state.biometricsEnabled = false
    state.showPinInput = true
    state.showError = true
    state.errorMessage = DeviceBiometry.currentText(
      named: .loginBiometricInvalidatedNoticeDevice, generic: .loginBiometricInvalidatedNotice)
  }

  /// Wraps the keys the PIN login opened in a biometric block, once. A block that cannot be made
  /// turns biometrics off, and the login goes on.
  private func enrolBiometricBlock() async throws {
    biometricEnrolDue = false
    do {
      try await biometricVault.enrol()
    } catch let cancellation as CancellationError {
      throw cancellation
    } catch {
      log.warning("Biometric block not made: \(errorTypeName(error))")
      _ = try await setBiometricsEnabledUseCase(.init(enabled: false))
      try? await biometricVault.removeBlock()
      state.biometricsEnabled = false
    }
  }

  private func showEmptyUser() {
    state.isLoading = false
    state.biometricsEnabled = false
    state.offeredBiometry = nil
    state.showPinInput = true
  }

  /// The screen's digits changed to `newPin`: only their count is kept. The PIN is checked at its
  /// sixth digit.
  public func onPinChange(_ newPin: String) {
    // The person is on the PIN: no second try, and a prompt that is not up yet stays down
    dropSecondTry()
    prompt?.cancel()
    let length = newPin.utf16.count
    state.pinLength = length
    state.showError = false
    state.errorMessage = ""

    if length == PinPolicy.length {
      validatePin(newPin)
    }
  }

  /// Starts the check of a PIN unless one is already running. A check that throws is no wrong PIN:
  /// it empties the pad and shows the error banner.
  private func validatePin(_ enteredPin: String) {
    if isValidating || unlockingPad == padsGone {
      // Nothing checks these digits, so the pad does not keep them
      state.pinLength = 0
      state.shouldResetPin = true
      return
    }
    isValidating = true
    let pad = padsGone
    launchWithErrorHandling(showGlobalBanner: true) { [self] in
      defer {
        isValidating = false
      }
      do {
        try await checkPin(enteredPin, pad: pad)
      } catch let cancellation as CancellationError {
        throw cancellation
      } catch is ChatsUnreadableError {
        showChatsUnreadable()
      } catch is ChatsDamagedError {
        showChatsDamaged()
      } catch {
        state.pinLength = 0
        state.shouldResetPin = true
        throw error
      }
    }
  }

  private func checkPin(_ enteredPin: String, pad: Int) async throws {
    // The unlock and the start of the session are one step, so the close of a lock cannot zero
    // the keys between them. It runs before loginSuccess, which opens the chat list: the session
    // is open before the chat list shows, even when the close of a lock still holds the start up.
    let validate = validatePinUseCase
    let params = ValidatePinUseCase.Params(enteredPin: enteredPin)
    let unlocked = try await authStateManager.unlockAndStartSession(
      unlock: { try await validate(params) },
      opened: { if case .success = $0 { true } else { false } },
      wanted: { [self] in isStillThere(pad) })
    // The pad went while the check ran: the attempt counted, and nothing opens
    if droppedPad == pad { return }
    switch unlocked {
    case .success:
      if authStateManager.isLocked { return closedAsItStarted() }
      let joining = try await recoverUnlessJoining()
      // A setup flag that was lost is written again, so the profile reads next time
      if setupFlagLost, !joining {
        try await repairSetupFlag()
        setupFlagLost = false
      }

      // The keys are in the gate: a biometric block is wrapped before the chat list shows
      if biometricEnrolDue { try await enrolBiometricBlock() }
      succeed()

    case .invalidPin:
      let remainingAttempts = try await firstPinAttemptInfo().remainingAttempts

      // The modal warns when one attempt is left before the lockout, in place of the inline
      // error.
      let shouldShowModal = remainingAttempts == 1
      let errorMessage: String =
        if shouldShowModal {
          ""
        } else if remainingAttempts > 1 {
          L10n.plural(.loginPinAttemptsRemaining, count: remainingAttempts)
        } else {
          L10n.string(.errorPinIncorrectRetry)
        }

      // The attempt counted; the message is for the pad it was typed on
      let isGone = pad != padsGone
      state.showError = !isGone && !shouldShowModal && !errorMessage.isEmpty
      state.errorMessage = isGone ? "" : errorMessage
      state.pinLength = 0
      state.showWrongPinModal = shouldShowModal
      state.shouldResetPin = true

    case .lockedOut:
      // No inline error: the lockout modal shows at once.
      state.showError = false
      state.errorMessage = ""
      state.pinLength = 0
      state.isLockedOut = true
      state.showWrongPinModal = true
      startLockoutCountdown()

    case .error(let errorType):
      // A check that could not run (the Keystore or the storage failed) is no wrong PIN: it says
      // so and clears the pad, so the person retypes against a clean field.
      let key: L10nKey =
        switch errorType {
        case .authenticationFailed: .errorAuthenticationFailedRetry
        case .validationError: .loginPinCheckFailed
        }
      state.showError = pad == padsGone
      state.errorMessage = pad == padsGone ? L10n.string(key) : ""
      state.pinLength = 0
      state.shouldResetPin = true
    }
  }

  /// The attempts as they are now: the first value of `GetPinAttemptInfoUseCase`, Kotlin's
  /// `first()`.
  ///
  /// - Throws: what the stream ends with, or Kotlin's `NoSuchElementException` text when it ends
  ///   with no value.
  private func firstPinAttemptInfo() async throws -> PinAttemptInfo {
    for try await info in getPinAttemptInfoUseCase() { return info }
    try Task.checkCancellation()
    throw KotlinException("Expected at least one element")
  }

  /// "Use PIN instead": the PIN layout, with nothing typed.
  public func switchToPin() {
    state.showPinInput = true
    state.pinLength = 0
    state.showError = false
    state.errorMessage = ""
  }

  /// The fingerprint button and the PIN pad's biometric key: the system prompt opens again.
  /// Refused while locked out, where Android's lockout modal keeps the button out of reach, and
  /// while a PIN is checked or has opened the session.
  public func requestBiometricAuthentication() {
    if state.isLockedOut || isValidating || loggedInPad == padsGone { return }
    if isPromptUnderWay {
      isTapWaiting = true
      return
    }
    dropSecondTry()
    isRefusedForNow = false
    // The prompt never comes over typed digits, so the pad lets them go
    if state.pinLength > 0 {
      state.pinLength = 0
      state.shouldResetPin = true
    }
    state.showError = false
    state.errorMessage = ""
    raisePrompt(pad: padsGone, byItself: false)
  }

  /// The warning or lockout modal closed: the digits clear, unless a lockout is running.
  public func onWrongPinModalDismissed() {
    state.showWrongPinModal = false
    state.shouldResetPin = !state.isLockedOut
  }

  /// The PIN pad is gone, and this view model can outlive it: the count of its digits and its
  /// message go, its biometric prompt comes down, and a check still running opens nothing.
  /// Android's `forgetTypedPin()`.
  public func forgetTypedPin() {
    pads.hide(self)
    padsGone += 1
    prompt?.cancel()
    prompt = nil
    isTapWaiting = false
    forgetRefusals()
    state.pinLength = 0
    state.showError = false
    state.errorMessage = ""
  }

  /// The session this check opened was closed as it started, behind a locked phone
  /// (`AppLockObserver`): the pad waits for the next PIN.
  private func closedAsItStarted() {
    state.pinLength = 0
    state.shouldResetPin = true
  }

  /// Asked once an unlock has succeeded, for the start of the session.
  private func isStillThere(_ pad: Int) -> Bool {
    if pad != padsGone { droppedPad = pad }
    return pad == padsGone
  }

  /// The screen cleared its digits.
  public func onPinResetHandled() {
    state.shouldResetPin = false
  }
}
