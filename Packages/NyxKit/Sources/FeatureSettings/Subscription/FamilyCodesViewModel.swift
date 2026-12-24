import NyxDomain
import NyxL10n
import Observation

/// What the Family codes screen shows.
public struct FamilyCodesUiState: Sendable, Equatable {
  public var codes: [String] = []
  public var isBusy = false
  public var error: FamilyCodesError?
  /// The issuer refused the set: the way out is to remove every code.
  public var isRejected = false
  /// The code the person is asked to confirm the removal of.
  public var removing: String?
  /// That removal may also cancel codes this phone does not know.
  public var removingCancelsOthers = false
  /// The person is asked to confirm the removal of every code.
  public var confirmingReset = false
  /// The person is asked whether to add a code, which may cancel codes this phone does not know.
  public var confirmingAdd = false

  public init() {}
}

/// Why the codes did not change.
public enum FamilyCodesError: Sendable, Equatable {
  case noPurchase
  case full
  case rejected
  case failed

  var key: L10nKey {
    switch self {
    case .noPurchase: .familyNoPurchase
    case .full: .familyFull
    case .rejected: .familyRejected
    case .failed: .familyFailed
    }
  }
}

/// Subscription, Family codes: the payer of a family plan makes up to four codes and hands each to
/// a person, who redeems it.
@MainActor
@Observable
public final class FamilyCodesViewModel: BaseViewModel {
  public private(set) var state = FamilyCodesUiState()

  private let service: any FamilyCodesService

  public init(service: any FamilyCodesService, globalErrorHandler: (any ErrorHandler)? = nil) {
    self.service = service
    super.init(logCategory: .settings, globalErrorHandler: globalErrorHandler)
  }

  public func onAppear() {
    launchWithErrorHandling { [self] in state.codes = await service.list() }
  }

  public func onAddClicked() {
    run { await $0.add(confirmed: false) }
  }

  public func onAddDismissed() {
    state.confirmingAdd = false
  }

  public func onAddConfirmed() {
    guard state.confirmingAdd else { return }
    state.confirmingAdd = false
    run { await $0.add(confirmed: true) }
  }

  public func onRemoveClicked(_ code: String) {
    guard !state.isBusy else { return }
    state.isBusy = true
    launchWithErrorHandling { [self] in
      defer { state.isBusy = false }
      state.removingCancelsOthers = !(await service.knowsAll())
      state.removing = code
    }
  }

  public func onRemoveDismissed() {
    state.removing = nil
  }

  public func onRemoveConfirmed() {
    guard let code = state.removing else { return }
    state.removing = nil
    run { await $0.remove(code) }
  }

  public func onResetClicked() {
    state.confirmingReset = true
  }

  public func onResetDismissed() {
    state.confirmingReset = false
  }

  public func onResetConfirmed() {
    guard state.confirmingReset else { return }
    state.confirmingReset = false
    run { await $0.reset() }
  }

  private func run(_ action: @escaping @Sendable (any FamilyCodesService) async -> SlotsResult) {
    guard !state.isBusy else { return }
    state.isBusy = true
    state.error = nil
    launchWithErrorHandling { [self] in
      defer { state.isBusy = false }
      switch await action(service) {
      case .done(let codes):
        state.codes = codes
        state.isRejected = false
      case .noFamilyPurchase: state.error = .noPurchase
      case .unconfirmed: state.confirmingAdd = true
      case .full: state.error = .full
      case .rejected:
        state.error = .rejected
        state.isRejected = true
      case .failed: state.error = .failed
      }
    }
  }
}
