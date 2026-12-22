import NyxDesignSystem
import NyxDomain
import Observation

/// What the presence check screen shows: nyx-android's `PresenceUiState`. `deadlineWallMs` is when
/// the check erases if nothing unlocks Nyx before, nil while it is off; it is shown on this screen
/// only.
public struct PresenceUiState: Sendable, Hashable {
  public var enabled: Bool
  public var interval: PresenceInterval
  public var deadlineWallMs: Int64?
  public var showEnableDialog: Bool
  /// Notifications are off in the system's settings, so no reminder can show.
  public var notificationsOff: Bool
  /// How many times the check could not be changed, so the screen says so each time.
  public var saveFailures: Int

  public init(
    enabled: Bool = false, interval: PresenceInterval = .defaultInterval,
    deadlineWallMs: Int64? = nil, showEnableDialog: Bool = false, notificationsOff: Bool = false,
    saveFailures: Int = 0
  ) {
    self.enabled = enabled
    self.interval = interval
    self.deadlineWallMs = deadlineWallMs
    self.showEnableDialog = showEnableDialog
    self.notificationsOff = notificationsOff
    self.saveFailures = saveFailures
  }
}

/// Settings, Security, Presence check.
///
/// Turning the check on and turning it off each go through the PIN step-up
/// first (`stepUp`); the PIN typed there is the unlock that restarts the countdown, and a duress
/// PIN typed there erases, as at every PIN prompt.
@MainActor
@Observable
public final class PresenceCheckViewModel: BaseViewModel {
  public private(set) var state = PresenceUiState()

  /// The PIN prompt this screen asks through.
  @ObservationIgnored public let stepUp: PinStepUpPrompt

  private let presenceCheck: PresenceCheck
  private let notificationsEnabled: @Sendable () async -> Bool

  public init(
    presenceCheck: PresenceCheck, pinStepUp: PinStepUp,
    notificationsEnabled: @escaping @Sendable () async -> Bool,
    globalErrorHandler: (any ErrorHandler)? = nil
  ) {
    self.presenceCheck = presenceCheck
    self.notificationsEnabled = notificationsEnabled
    stepUp = pinStepUp.prompt()
    super.init(logCategory: .settings, globalErrorHandler: globalErrorHandler)
  }

  /// Reads the check as it stands, as the deadline moves with every unlock, and whether the
  /// reminders can show. Called each time the screen appears and when the app comes back.
  public func refresh() {
    let status = presenceCheck.status()
    state.enabled = status != nil
    if let status { state.interval = status.interval }
    state.deadlineWallMs = status?.deadlineWallMs
    launchWithErrorHandling { [self] in
      state.notificationsOff = await !notificationsEnabled()
    }
  }

  /// The switch: on opens the interval sheet first, off goes straight to the PIN.
  public func onToggle(_ on: Bool) {
    if on {
      state.showEnableDialog = true
    } else {
      stepUp.require { [self] in apply(enabled: false, interval: state.interval) }
    }
  }

  public func onEnableConfirmed() {
    state.showEnableDialog = false
    stepUp.require { [self] in apply(enabled: true, interval: state.interval) }
  }

  public func onEnableDismissed() {
    state.showEnableDialog = false
  }

  /// A rung of the sheet that turning the check on opens.
  public func onIntervalPicked(_ interval: PresenceInterval) {
    state.interval = interval
  }

  /// Drops the step-up when the screen leaves for good.
  override public func onCleared() {
    stepUp.dismiss()
    super.onCleared()
  }

  private func apply(enabled: Bool, interval: PresenceInterval) {
    if presenceCheck.configure(enabled: enabled, interval: interval) {
      state.interval = interval
    } else {
      // Nothing changed: the screen keeps what the check says, and the user is told
      state.saveFailures += 1
    }
    refresh()
  }
}
