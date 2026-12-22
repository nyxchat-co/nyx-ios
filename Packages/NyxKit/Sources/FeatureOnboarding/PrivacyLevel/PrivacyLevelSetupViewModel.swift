import NyxDomain
import Observation

/// Where the step leads on: the routes of nyx-android's `Destinations` that
/// `PrivacyLevelSetupViewModel.nextRoute` picks.
public enum PostPrivacyLevelRoute: String, Sendable, Hashable, CaseIterable {
  case appearanceSetup = "appearance_setup"
  case linkJoin = "link_join"
}

/// Onboarding, after the PIN: the first choice of a privacy level. Nothing is preselected, so the
/// person's tap is the choice, and Continue stays off until there is one.
@MainActor
@Observable
public final class PrivacyLevelSetupViewModel {
  /// The levels the build offers: Standard alone when it carries no onion address.
  public let levels: [PrivacyLevel]
  /// The level the person tapped, or nil before the first tap.
  public private(set) var selected: PrivacyLevel?
  /// The choice is being stored.
  public private(set) var isSaving = false
  /// The last attempt to store the choice failed, and the step stays.
  public private(set) var failed = false

  @ObservationIgnored private let choose: ChooseInitialPrivacyLevelUseCase
  @ObservationIgnored private let flow: RestoreFlowStore

  public init(choose: ChooseInitialPrivacyLevelUseCase, flow: RestoreFlowStore) {
    self.choose = choose
    self.flow = flow
    levels = choose.offersTor ? PrivacyLevel.allCases : [.standard]
  }

  /// Where the step leads on: a device joining an account goes to its code, anyone else on to the
  /// appearance step.
  public var nextRoute: PostPrivacyLevelRoute {
    flow.mode == .linkDevice ? .linkJoin : .appearanceSetup
  }

  public var canContinue: Bool { selected != nil && !isSaving }

  public func select(_ level: PrivacyLevel) {
    guard !isSaving else { return }
    selected = level
    failed = false
  }

  /// Stores the tapped level.
  ///
  /// - Returns: whether the step is done.
  public func confirm() async -> Bool {
    guard let level = selected, !isSaving else { return false }
    isSaving = true
    defer { isSaving = false }
    failed = !(await choose(level))
    return !failed
  }
}
