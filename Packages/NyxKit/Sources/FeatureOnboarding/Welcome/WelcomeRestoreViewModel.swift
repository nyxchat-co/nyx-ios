import NyxDomain
import NyxFoundation
import Observation

/// What the restore part of Welcome shows.
public struct WelcomeRestoreUiState: Sendable, Hashable {
  /// The choice between a transfer and a backup file is showing.
  public var showChoice: Bool

  public init(showChoice: Bool = false) {
    self.showChoice = showChoice
  }
}

/// The "Restore or transfer from old phone" part of Welcome: the choice, the memory of it through
/// PIN setup (`RestoreFlowStore`) and the notice a failed restore leaves behind. nyx-android's
/// `WelcomeRestoreViewModel`.
///
/// Android looks for the note a wiped phone leaves in its `init`. Here it is looked for when the
/// screen first appears (`onAppear()`), as `WelcomeViewModel` loads its languages, and building the
/// view model does nothing: SwiftUI builds a screen's view model on every evaluation of its parent
/// and keeps only the first.
@MainActor
@Observable
public final class WelcomeRestoreViewModel: BaseViewModel {
  public private(set) var state = WelcomeRestoreUiState()

  /// Why the last restore failed, until dismissed.
  public private(set) var notice: RestoreNotice?

  /// Where the choice leads: the PIN setup, or the login of a device that is set up already.
  @ObservationIgnored public let destinations = ViewModelEvents<WelcomeDestination>()

  @ObservationIgnored
  private let getStartDestinationUseCase: any NoParamsUseCase<GetStartDestinationUseCase.Result>
  @ObservationIgnored private let flow: RestoreFlowStore
  @ObservationIgnored private let erasedNotice: any ErasedNoticeStore
  @ObservationIgnored private var hasAppeared = false

  public init(
    getStartDestinationUseCase: any NoParamsUseCase<GetStartDestinationUseCase.Result>,
    flow: RestoreFlowStore,
    erasedNotice: any ErasedNoticeStore,
    globalErrorHandler: (any ErrorHandler)? = nil
  ) {
    self.getStartDestinationUseCase = getStartDestinationUseCase
    self.flow = flow
    self.erasedNotice = erasedNotice
    super.init(logCategory: .onboarding, globalErrorHandler: globalErrorHandler)
  }

  /// The screen has appeared: follows the notice, and turns the note of an erased phone into one
  /// the first time, as Android's `init` does; does nothing on later calls.
  public func onAppear() {
    guard !hasAppeared else { return }
    hasAppeared = true
    launchWithErrorHandling { [self] in
      // The restart after "transfer to a new phone" or "erase Nyx from this phone" lands here. The
      // note is a file, read off the main actor.
      let notice = erasedNotice
      switch await Task.detached(operation: { notice.consume() }).value {
      case .moved: flow.fail(.phoneErased)
      case .linkUnfinished: flow.fail(.linkUnfinished)
      case .linkNoSpace: flow.fail(.linkNoSpace)
      case nil: break
      }
    }
    launchWithErrorHandling { [self] in
      for await next in flow.observeNotice() {
        notice = next
      }
    }
  }

  public func onRestoreOrTransferClicked() {
    state = WelcomeRestoreUiState(showChoice: true)
  }

  public func onChoiceDismissed() {
    state = WelcomeRestoreUiState(showChoice: false)
  }

  /// The user picked `mode`: remember it, then go through the normal PIN setup first. A device whose
  /// key vault is there and cannot be checked keeps the screen, with the error in a banner.
  public func onModeChosen(_ mode: RestoreMode) {
    state = WelcomeRestoreUiState(showChoice: false)
    launchWithErrorHandling { [self] in
      let destination: WelcomeDestination
      do {
        let result = try await getStartDestinationUseCase()
        switch result.destination {
        // Onboarding already finished here: there is nothing to restore onto.
        case .login: destination = .login
        case .welcome: destination = .pinCodeSetUp
        case .undecided:
          handleError(AppError.unknownError())
          return
        }
      } catch let cancellation as CancellationError {
        throw cancellation
      } catch {
        destination = .pinCodeSetUp
      }
      if destination == .pinCodeSetUp { flow.choose(mode) }
      destinations.send(destination)
    }
  }

  public func onNoticeDismissed() {
    flow.dismissNotice()
  }
}
