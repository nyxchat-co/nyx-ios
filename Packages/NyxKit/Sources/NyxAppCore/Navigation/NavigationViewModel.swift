import NyxDomain
import Observation

/// Where the app opens.
///
/// The check runs when the root view first appears (`start()`), not in the initializer. Until it
/// answers there is no start destination, and the root shows nothing rather than a default route.
@MainActor
@Observable
public final class NavigationViewModel: BaseViewModel {
  /// The route the stack opens on, nil until the check answers.
  public private(set) var startDestination: String?

  @ObservationIgnored private let getStartDestination:
    any NoParamsUseCase<GetStartDestinationUseCase.Result>
  @ObservationIgnored private let setSetupCompletedState: @MainActor (Bool) -> Void
  @ObservationIgnored private var started = false

  /// - Parameter setSetupCompletedState: `authStateManager.setSetupCompletedState`, which the
  ///   socket's initializer and the modal host wait on.
  public init(
    getStartDestination: any NoParamsUseCase<GetStartDestinationUseCase.Result>,
    setSetupCompletedState: @escaping @MainActor (Bool) -> Void
  ) {
    self.getStartDestination = getStartDestination
    self.setSetupCompletedState = setSetupCompletedState
    super.init(logCategory: .onboarding)
  }

  /// Runs the check once.
  public func start() {
    guard !started else { return }
    started = true
    launchWithErrorHandling { [weak self] in
      guard let self else { return }
      // The use case throws only a cancellation: every other failure falls back to WELCOME with
      // `checkFailed` set, or to LOGIN when a committed vault says the setup finished.
      let result = try await getStartDestination()
      // LOGIN is always a finished setup, a lost setup flag included, and the session of a login
      // needs the flag to lock. A failed check that fell back to WELCOME says nothing about this
      // device's setup, so it leaves the flag alone.
      if result.destination == .login {
        setSetupCompletedState(true)
      } else if !result.checkFailed {
        setSetupCompletedState(false)
      }
      startDestination =
        switch result.destination {
        case .login: Destinations.login
        case .welcome: Destinations.welcome
        }
    }
  }
}
