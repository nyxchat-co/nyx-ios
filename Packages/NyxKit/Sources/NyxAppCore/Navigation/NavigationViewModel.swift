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
/// undecided runs again when the phone is unlocked and when the app comes to the foreground. On an
/// unlocked phone in the foreground it runs once more by itself, and when that is undecided too the
/// root says that something went wrong (`startFailed`) until a later check decides.
@MainActor
@Observable
public final class NavigationViewModel: BaseViewModel {
  /// The route the stack opens on, nil until the check answers.
  public private(set) var startDestination: String?
  /// Whether the check read that no setup finished on this phone. A failed check says nothing.
  public private(set) var hasNoAccount = false
  /// Whether the check could not decide twice on an unlocked phone in the foreground.
  public private(set) var startFailed = false

  static let retryDelay: Duration = .seconds(1)

  @ObservationIgnored private let getStartDestination:
    any NoParamsUseCase<GetStartDestinationUseCase.Result>
  @ObservationIgnored private let protectedData: any ProtectedDataSource
  @ObservationIgnored private let setSetupCompletedState: @MainActor (Bool) -> Void
  @ObservationIgnored private let clock: any Clock<Duration>
  @ObservationIgnored private var started = false
  @ObservationIgnored private var isActive = false
  /// The second look after an undecided check, one for each unlock.
  @ObservationIgnored private var retry: Task<Void, Never>?
  @ObservationIgnored private var hasRetried = false
  @ObservationIgnored private var checkRequested = false
  @ObservationIgnored private var isChecking = false

  /// - Parameter setSetupCompletedState: `authStateManager.setSetupCompletedState`, which the
  ///   socket's initializer and the modal host wait on.
  public init(
    getStartDestination: any NoParamsUseCase<GetStartDestinationUseCase.Result>,
    protectedData: any ProtectedDataSource,
    setSetupCompletedState: @escaping @MainActor (Bool) -> Void,
    clock: any Clock<Duration> = ContinuousClock()
  ) {
    self.getStartDestination = getStartDestination
    self.protectedData = protectedData
    self.setSetupCompletedState = setSetupCompletedState
    self.clock = clock
    super.init(logCategory: .onboarding)
  }

  /// Runs the check, now or as the phone is unlocked. Later calls do nothing.
  public func start() {
    guard !started else { return }
    started = true
    protectedData.observe { [weak self] isAvailable in
      guard let self else { return }
      if isAvailable {
        check()
      } else {
        retry?.cancel()
        retry = nil
        hasRetried = false
        startFailed = false
      }
    }
    if protectedData.isAvailable { check() }
  }

  /// The app is in the foreground: a check that has not decided yet runs again.
  public func sceneBecameActive() {
    isActive = true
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
      startFailed = false
      startDestination = Destinations.login
    case .welcome:
      if !result.checkFailed {
        hasNoAccount = true
        setSetupCompletedState(false)
      }
      startFailed = false
      startDestination = Destinations.welcome
    case .undecided:
      log.warning("Start check undecided: the setup or the key vault cannot be read")
      guard isActive, protectedData.isAvailable else { return }
      if hasRetried {
        startFailed = true
      } else if retry == nil {
        // The unlock and the return to the foreground come together, and what was unreadable a
        // moment ago may be readable now
        retry = launchWithErrorHandling { [weak self, clock] in
          try await clock.sleep(for: Self.retryDelay)
          self?.hasRetried = true
          self?.check()
        }
      }
    }
  }
}
