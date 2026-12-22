/// One screen on the back stack: a concrete route and the destination it resolves to, with an id
/// of its own, as a `NavBackStackEntry` has one. The screen's view models live as long as the
/// entry (`ScreenStore`).
public struct BackStackEntry: Hashable, Sendable, Identifiable {
  public let id: Int
  public let route: String
  public let destination: AppDestination
}

/// The back stack and what each `NavigationEvent` does to it: `NavController.handleNavigationEvent`
/// over Navigation Compose's back stack, with the app's gate rule.
///
/// A pure value, so the tests drive it as Android's tests drive a `TestNavHostController`. The
/// bottom entry is the `NavHost`'s start destination until an event clears the stack.
public struct BackStack: Hashable, Sendable {
  public private(set) var entries: [BackStackEntry]
  private var nextId: Int
  /// The screens a park took off the stack, which the resume of the session puts back.
  private var parkedRoutes: [String] = []

  /// A stack holding `startRoute` only, or nothing for a route of no destination.
  public init(startRoute: String) {
    entries = []
    nextId = 0
    push(startRoute)
  }

  /// The concrete routes from the bottom up.
  public var routes: [String] { entries.map(\.route) }

  /// The destinations' patterns from the bottom up: Android's tests' `screenRoutes`, the
  /// `destination.route` of each entry.
  public var screenRoutes: [String] { entries.map(\.destination.pattern) }

  public var current: BackStackEntry? { entries.last }

  /// The entry under the top one: `previousBackStackEntry`. Nil leaves Back nothing to return to.
  public var previous: BackStackEntry? { entries.count > 1 ? entries[entries.count - 2] : nil }

  /// Carries `event` out.
  public mutating func handle(_ event: NavigationEvent) {
    switch event {
    case .navigate(let route, let options):
      navigate(route, options: options)
    case .navigateUp:
      navigateUp()
    case .popUpTo(let route, let inclusive):
      // The screens a park keeps aside are popped where they wait, so a tap on a notification
      // finds the main screen on top after the resume
      if let index = parkedRoutes.lastIndex(where: {
        $0 == route || AppDestination(route: $0)?.pattern == route
      }) {
        parkedRoutes.removeSubrange((inclusive ? index : index + 1)...)
      }
      // Never past the app lock or the welcome screen (`popsGate`).
      if !popsGate(route: route, inclusive: inclusive) {
        popBackStack(to: route, inclusive: inclusive)
      }
    case .navigateAndClearStack(let route):
      // `popUpTo(graph.id) { inclusive = true }`: everything goes.
      guard AppDestination(route: route) != nil else { return }
      parkedRoutes = []
      replaceEntries(with: [route])
    case .parkToLogin:
      // The park hides the hidden chats again, so nothing from them on up comes back
      parkedRoutes = entries.prefix { !Self.hiddenRoutes.contains($0.destination.pattern) }
        .filter {
          !Destinations.gateRoutes.contains($0.destination.pattern)
            && $0.destination != .setupSubscription
        }
        .map(\.route)
      replaceEntries(with: [Destinations.login])
    case .restoreParked(let fallback):
      let routes = parkedRoutes.isEmpty ? [fallback] : parkedRoutes
      parkedRoutes = []
      replaceEntries(with: routes)
    }
  }

  /// Empties the stack and pushes `routes` as new entries, from the bottom up.
  private mutating func replaceEntries(with routes: [String]) {
    entries.removeAll()
    for route in routes { push(route) }
  }

  /// `NavController.navigate(route, builder)`: the `popUpTo` first, then the single-top check
  /// against the new top, then the push. A route of no destination changes nothing.
  ///
  /// Single top keeps the top entry when it shows the same route. On a route of the same
  /// destination with other arguments the top entry gives way to a new one: Android hands the
  /// new arguments to the entry it keeps, and an iOS screen takes its arguments when it is made.
  private mutating func navigate(_ route: String, options: NavOptions) {
    guard let destination = AppDestination(route: route) else { return }
    if let popUpTo = options.popUpTo {
      let held = entries.contains { Self.matches($0, popUpTo.route) }
      let target = held ? popUpTo : (options.otherwisePopUpTo ?? popUpTo)
      popBackStack(to: target.route, inclusive: target.inclusive)
    }
    if options.launchSingleTop, let top = entries.last,
      top.destination.pattern == destination.pattern
    {
      if top.route == route { return }
      entries.removeLast()
    }
    push(route)
  }

  /// `navigateUp()`: pops the top entry unless it is the last one, as an app with no parent
  /// activity does.
  private mutating func navigateUp() {
    guard entries.count > 1 else { return }
    entries.removeLast()
  }

  /// `popBackStack(route, inclusive)`: pops down to the newest entry `route` names, a concrete
  /// route or a destination's pattern, and that entry too when `inclusive`. A route the stack does
  /// not hold changes nothing.
  private mutating func popBackStack(to route: String, inclusive: Bool) {
    guard let index = entries.lastIndex(where: { Self.matches($0, route) }) else { return }
    entries.removeSubrange((inclusive ? index : index + 1)...)
  }

  /// Whether a `PopUpTo` would pop a gate: the current screen is one, or the pop takes one with it.
  private func popsGate(route: String, inclusive: Bool) -> Bool {
    if let current, Destinations.gateRoutes.contains(current.destination.pattern) { return true }
    return inclusive && Destinations.gateRoutes.contains(route)
  }

  private mutating func push(_ route: String) {
    guard let destination = AppDestination(route: route) else { return }
    entries.append(BackStackEntry(id: nextId, route: route, destination: destination))
    nextId += 1
  }

  private static let hiddenRoutes: Set<String> = [
    Destinations.hiddenCode, Destinations.hiddenChats,
  ]

  private static func matches(_ entry: BackStackEntry, _ route: String) -> Bool {
    entry.route == route || entry.destination.pattern == route
  }
}
