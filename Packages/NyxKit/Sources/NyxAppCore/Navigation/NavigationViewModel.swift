import FeatureLock
import NyxDomain
import Observation

/// Where the app opens.
///
/// The check runs when the root view first appears (`start()`), not in the initializer. Until it
/// answers there is no start destination, and the root shows nothing rather than a default route.
///
/// A VoIP push or a background task launches the app on a locked phone, where neither the setup
/// flag nor the vault can be read. The check waits for the protected data there, and one that ended
/// undecided runs again when the phone is unlocked and when the app comes to the foreground.
@MainActor
@Observable
public final class NavigationViewModel: BaseViewModel {
  /// The route the stack opens on, nil until the check answers.
  public private(set) var startDestination: String?
  /// Whether the check read that no setup finished on this phone. A failed check says nothing.
  public private(set) var hasNoAccount = false

  @ObservationIgnored private let getStartDestination:
    any NoParamsUseCase<GetStartDestinationUseCase.Result>
  @ObservationIgnored private let protectedData: any ProtectedDataSource
  @ObservationIgnored private let setSetupCompletedState: @MainActor (Bool) -> Void
  @ObservationIgnored private var started = false
  @ObservationIgnored private var checkRequested = false
  @ObservationIgnored private var isChecking = false

  /// - Parameter setSetupCompletedState: `authStateManager.setSetupCompletedState`, which the
  ///   socket's initializer and the modal host wait on.
  public init(
    getStartDestination: any NoParamsUseCase<GetStartDestinationUseCase.Result>,
    protectedData: any ProtectedDataSource,
    setSetupCompletedState: @escaping @MainActor (Bool) -> Void
  ) {
    self.getStartDestination = getStartDestination
    self.protectedData = protectedData
    self.setSetupCompletedState = setSetupCompletedState
    super.init(logCategory: .onboarding)
  }

  /// Runs the check, now or as the phone is unlocked. Later calls do nothing.
  public func start() {
    guard !started else { return }
    started = true
    protectedData.observe { [weak self] isAvailable in
      if isAvailable { self?.check() }
    }
    if protectedData.isAvailable { check() }
  }

  /// The app is in the foreground: a check that has not decided yet runs again.
  public func sceneBecameActive() {
    guard started, protectedData.isAvailable else { return }
    check()
  }

  /// Runs the check unless it has decided. A request that comes while a check runs makes it run
  /// once more, since that one may have read a phone that was still locked.
  private func check() {
    guard startDestination == nil else { return }
    checkRequested = true
    guard !isChecking else { return }
    isChecking = true
    launchWithErrorHandling { [weak self] in
      guard let self else { return }
      defer { isChecking = false }
      while checkRequested, startDestination == nil {
        checkRequested = false
        // The use case throws only a cancellation
        settle(try await getStartDestination())
      }
    }
  }

  private func settle(_ result: GetStartDestinationUseCase.Result) {
    switch result.destination {
    case .login:
      // A finished setup, a lost setup flag included, and the session of a login needs the flag to
      // lock
      setSetupCompletedState(true)
      startDestination = Destinations.login
    case .welcome:
      if !result.checkFailed {
        hasNoAccount = true
        setSetupCompletedState(false)
      }
      startDestination = Destinations.welcome
    case .undecided:
      log.warning("Start check undecided: the setup or the key vault cannot be read")
    }
  }
}
