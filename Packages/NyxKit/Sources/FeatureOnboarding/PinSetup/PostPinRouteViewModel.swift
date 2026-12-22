import NyxDomain

/// Where onboarding goes once the PIN is saved: the routes of nyx-android's `Destinations` that
/// `PostPinRouteViewModel.nextRoute()` picks, with the Android route names as raw values.
public enum PostPinRoute: String, Sendable, Hashable, CaseIterable {
  /// The user chose to restore a backup file on Welcome (`RESTORE_FILE`).
  case restoreFile = "restore_file"
  /// The user chose to receive a transfer from the old phone (`RESTORE_TRANSFER`).
  case restoreTransfer = "restore_transfer"
  /// Nothing to restore, or a device joining an account: the choice of a privacy level
  /// (`PRIVACY_LEVEL_SETUP`), which leads on to appearance and biometrics, or to the link code.
  case privacyLevelSetup = "privacy_level_setup"
}

/// Where onboarding goes once the PIN is saved: the choice of a privacy level, which leads on to
/// the appearance and biometrics steps, or, when the user chose to restore on Welcome (`RestoreFlowStore`), the
/// restore screen instead of the profile steps.
@MainActor
public final class PostPinRouteViewModel {
  private let flow: RestoreFlowStore

  public init(flow: RestoreFlowStore) {
    self.flow = flow
  }

  /// The route to open after the PIN.
  public func nextRoute() -> PostPinRoute {
    switch flow.mode {
    case .fromFile: .restoreFile
    case .fromTransfer: .restoreTransfer
    case .linkDevice, nil: .privacyLevelSetup
    }
  }

  /// Whether the route replaces the PIN screen on the stack: a restore does, the profile steps
  /// do not.
  public var isRestore: Bool { flow.mode != nil }
}
