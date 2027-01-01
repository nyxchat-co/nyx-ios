import NyxDesignSystem
import NyxDomain
import NyxFoundation
import Observation

/// What the delete account screen shows: nyx-android's `DeleteAccountUiState`. The question, the
/// work in progress, the failure with its two ways on, or the wipe failure with one.
public struct DeleteAccountUiState: Sendable, Hashable {
  public var confirming: Bool
  public var working: Bool
  public var failed: Bool
  /// With `failed`: we are already out of a group that a try handed over.
  public var groupsLeft: Bool
  /// The server deleted the account but this phone could not be wiped: only "Erase this phone
  /// only" is left.
  public var wipeFailed: Bool

  public init(
    confirming: Bool = false, working: Bool = false, failed: Bool = false,
    groupsLeft: Bool = false, wipeFailed: Bool = false
  ) {
    self.confirming = confirming
    self.working = working
    self.failed = failed
    self.groupsLeft = groupsLeft
    self.wipeFailed = wipeFailed
  }
}

/// Settings, Delete account.
///
/// The screen reads which groups would go to a next admin (`groups`). Nothing is deleted or sent
/// before the confirmation and the PIN step-up (`stepUp`): the button asks, the confirmation moves
/// to the PIN, and only a right PIN starts the delete. The use case is built when it is first
/// needed: it reaches the database and Navia, which nothing may build before the PIN opens the key
/// gate.
@MainActor
@Observable
public final class DeleteAccountViewModel: BaseViewModel {
  public private(set) var state = DeleteAccountUiState()
  /// The groups the account administers with others in them, without the hidden ones, whose names
  /// stay off this screen.
  public private(set) var groups: [AdminGroup] = []
  /// Whether the delete hands groups over at all, which at Maximum and on a linked device it does
  /// not.
  public private(set) var handsOver = true
  /// Stays once a try has handed a group over, whatever the next one does.
  @ObservationIgnored private var groupsLeft = false

  /// The PIN prompt this screen asks through.
  @ObservationIgnored public let stepUp: PinStepUpPrompt

  @ObservationIgnored private let deleteAccount: @MainActor () -> DeleteAccountUseCase

  public init(
    deleteAccount: @escaping @MainActor () -> DeleteAccountUseCase, pinStepUp: PinStepUp,
    globalErrorHandler: (any ErrorHandler)? = nil
  ) {
    self.deleteAccount = deleteAccount
    stepUp = pinStepUp.prompt()
    super.init(logCategory: .settings, globalErrorHandler: globalErrorHandler)
  }

  /// Reads what the screen says about groups; safe to repeat.
  public func onAppear() {
    launchWithErrorHandling { [self] in
      let useCase = deleteAccount()
      handsOver = await useCase.handsOverGroups()
      do {
        groups = try await useCase.adminGroups().filter { !$0.hidden }
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        // The list only tells: the delete goes on without it
        log.warning("Groups not read: \(errorTypeName(error))")
      }
    }
  }

  public func onDeleteClicked() {
    if state.working { return }
    state = DeleteAccountUiState(confirming: true)
  }

  public func onConfirmDismissed() {
    state.confirming = false
  }

  public func onConfirmed() {
    state.confirming = false
    stepUp.require { [self] in runDelete() }
  }

  /// "Try again" after a failure: the person already confirmed and typed the PIN for this screen.
  public func onRetry() {
    if state.working { return }
    runDelete()
  }

  /// "Erase this phone only": the same wipe, with no call to the server. The use case opens
  /// Welcome itself.
  public func onEraseOnly() {
    if state.working { return }
    state = DeleteAccountUiState(working: true)
    launchWithErrorHandling { [self] in
      do {
        try await deleteAccount().eraseOnly()
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        log.warning("Erase failed: \(errorTypeName(error))")
        state = DeleteAccountUiState(wipeFailed: true)
      }
    }
  }

  /// Drops the step-up when the screen leaves for good.
  override public func onCleared() {
    stepUp.dismiss()
    super.onCleared()
  }

  private func runDelete() {
    if state.working { return }
    state = DeleteAccountUiState(working: true)
    launchWithErrorHandling { [self] in
      let outcome = await deleteAccount()()
      switch outcome {
      case .failed, .failedHandedOver:
        groupsLeft = groupsLeft || outcome == .failedHandedOver
        state = DeleteAccountUiState(failed: true, groupsLeft: groupsLeft)
        onAppear()
      case .wipeFailed: state = DeleteAccountUiState(wipeFailed: true)
      // The use case opens Welcome itself, so the screen stays on its progress
      case .deleted: break
      }
    }
  }
}
