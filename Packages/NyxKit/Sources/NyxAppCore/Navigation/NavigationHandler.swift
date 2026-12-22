/// What a `navigate` call asks of the back stack besides the push: the parts of Android's
/// `NavOptionsBuilder` the app uses.
public struct NavOptions: Hashable, Sendable {
  /// Pop the stack down to the newest entry of a route first.
  public struct PopUpTo: Hashable, Sendable {
    public var route: String
    /// Whether that entry goes too.
    public var inclusive: Bool

    public init(_ route: String, inclusive: Bool = false) {
      self.route = route
      self.inclusive = inclusive
    }
  }

  public var popUpTo: PopUpTo?
  /// What to pop to instead when the stack holds no entry of `popUpTo`.
  public var otherwisePopUpTo: PopUpTo?
  /// Reuse the top entry instead of pushing a second one of its destination.
  public var launchSingleTop: Bool

  public init(
    popUpTo: PopUpTo? = nil, otherwisePopUpTo: PopUpTo? = nil, launchSingleTop: Bool = false
  ) {
    self.popUpTo = popUpTo
    self.otherwisePopUpTo = otherwisePopUpTo
    self.launchSingleTop = launchSingleTop
  }
}

/// One request to the router.
public enum NavigationEvent: Hashable, Sendable {
  case navigate(route: String, options: NavOptions = NavOptions())
  case navigateUp
  case popUpTo(route: String, inclusive: Bool = false)
  case navigateAndClearStack(route: String)
  /// The session parked: the screens are kept aside and the stack is cleared to the login screen,
  /// which a resume or the PIN replaces. Any later `navigateAndClearStack` drops what was kept.
  case parkToLogin
  /// The parked session resumed: the screens kept aside come back as new entries, or `fallback`
  /// when none were kept.
  case restoreParked(fallback: String)
}

/// Where the screens and the app's services ask to navigate.
///
/// Safe from any thread: the app lock asks from the lifecycle's callbacks and the modal host from
/// the main actor. The router carries the requests out in the order they came.
public protocol NavigationHandler: Sendable {
  func navigate(_ route: String, options: NavOptions)
  func navigateUp()
  func popUpTo(_ route: String, inclusive: Bool)
  func navigateAndClearStack(_ route: String)
  func parkToLogin()
  func restoreParked(fallback: String)
}

extension NavigationHandler {
  public func navigate(_ route: String) {
    navigate(route, options: NavOptions())
  }

  public func popUpTo(_ route: String) {
    popUpTo(route, inclusive: false)
  }

  /// Makes the call `event` stands for.
  public func send(_ event: NavigationEvent) {
    switch event {
    case .navigate(let route, let options): navigate(route, options: options)
    case .navigateUp: navigateUp()
    case .popUpTo(let route, let inclusive): popUpTo(route, inclusive: inclusive)
    case .navigateAndClearStack(let route): navigateAndClearStack(route)
    case .parkToLogin: parkToLogin()
    case .restoreParked(let fallback): restoreParked(fallback: fallback)
    }
  }
}

/// The app's one `NavigationHandler`: nyx-android's `NavigationHandlerImpl`, a buffered channel
/// the navigation host drains.
///
/// The requests queue on an unbounded stream until the router reads them, as Android's
/// `Channel.BUFFERED` keeps the events sent before `MainNavigation` collects. The stream has one
/// reader, the router.
public final class NavigationHandlerImpl: NavigationHandler {
  /// The requests, in the order they were made.
  public let navigationEvents: AsyncStream<NavigationEvent>
  private let continuation: AsyncStream<NavigationEvent>.Continuation

  public init() {
    (navigationEvents, continuation) = AsyncStream.makeStream(bufferingPolicy: .unbounded)
  }

  public func navigate(_ route: String, options: NavOptions) {
    continuation.yield(.navigate(route: route, options: options))
  }

  public func navigateUp() {
    continuation.yield(.navigateUp)
  }

  public func popUpTo(_ route: String, inclusive: Bool) {
    continuation.yield(.popUpTo(route: route, inclusive: inclusive))
  }

  public func navigateAndClearStack(_ route: String) {
    continuation.yield(.navigateAndClearStack(route: route))
  }

  public func parkToLogin() {
    continuation.yield(.parkToLogin)
  }

  public func restoreParked(fallback: String) {
    continuation.yield(.restoreParked(fallback: fallback))
  }
}
