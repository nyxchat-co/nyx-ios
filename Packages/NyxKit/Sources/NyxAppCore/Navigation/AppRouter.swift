import NyxDomain
import NyxFoundation
import Observation

/// The app's back stack and the requests that change it: what `MainNavigation`'s `NavController`
/// and `ObserveNavigationEvents` do on Android.
///
/// The router lives as long as the process, in the app's shell, so a scene that disconnects
/// and connects again in the same process shows the same screens, as an activity recreated in its
/// process restores its back stack. A new process starts on the start destination: nothing of the
/// stack is saved (see parity.md, Platform differences, Process death).
///
/// It drains the app's `NavigationHandlerImpl` from `start()` on, in the order the requests came.
/// Until the start destination is known there is no stack, and the requests wait, as the
/// `NavHost` is not composed before `NavigationViewModel` answers.
@MainActor
@Observable
public final class AppRouter {
  /// The back stack, nil until the start destination is known.
  public private(set) var stack: BackStack?
  /// How many requests the router has carried out, which a test waits on.
  @ObservationIgnored private(set) var eventsApplied = 0

  @ObservationIgnored private let navigationEvents: AsyncStream<NavigationEvent>
  @ObservationIgnored private var pending: [NavigationEvent] = []
  @ObservationIgnored private let drain = TaskBag()
  /// The view models of the screens on the stack, each kept as long as its entry.
  @ObservationIgnored let screens = ScreenStore()

  public init(navigationEvents: AsyncStream<NavigationEvent>) {
    self.navigationEvents = navigationEvents
  }

  /// Starts carrying out the requests. Called once; later calls do nothing.
  public func start() {
    guard drain.isEmpty else { return }
    let events = navigationEvents
    drain.add(
      Task { @MainActor [weak self] in
        for await event in events {
          self?.receive(event)
        }
      })
  }

  /// Opens the stack on `route`, the start destination, and carries out the requests that waited
  /// for it. Only the first call counts.
  public func setStartDestination(_ route: String) {
    guard stack == nil else { return }
    stack = BackStack(startRoute: route)
    let waiting = pending
    pending = []
    waiting.forEach(apply)
  }

  /// The screens above the bottom one: what `NavigationStack` pushes. Setting a shorter path pops
  /// the entries the system's back gesture took off.
  var path: [BackStackEntry] {
    get { Array(stack?.entries.dropFirst() ?? []) }
    set {
      guard let current = stack, newValue.count < current.entries.count - 1 else { return }
      for _ in newValue.count..<(current.entries.count - 1) {
        apply(.navigateUp)
      }
    }
  }

  /// Whether the top screen is past onboarding and the lock: `currentRoute in
  /// POST_ONBOARDING_ROUTES`.
  public var isPastOnboarding: Bool { Self.isPastOnboarding(stack?.current) }

  nonisolated static func isPastOnboarding(_ entry: BackStackEntry?) -> Bool {
    guard let entry else { return false }
    return Destinations.postOnboardingRoutes.contains(entry.destination.pattern)
  }

  private func receive(_ event: NavigationEvent) {
    guard stack != nil else {
      pending.append(event)
      return
    }
    apply(event)
  }

  private func apply(_ event: NavigationEvent) {
    stack?.handle(event)
    eventsApplied += 1
    screens.keep(Set(stack?.entries.map(\.id) ?? []))
  }
}

/// The view models of the screens on the back stack, each kept for as long as its entry is on the
/// stack: the `ViewModelStore` of a `NavBackStackEntry`, which Hilt's `hiltViewModel()` reads. A
/// view model of an entry that left the stack is cleared (`BaseViewModel.clear()`).
@MainActor
final class ScreenStore {
  private var objects: [Key: AnyObject] = [:]

  private struct Key: Hashable {
    let entry: Int
    let type: ObjectIdentifier
  }

  /// The `T` of `entry`, made by `make` the first time it is asked for.
  func object<T: AnyObject>(_ type: T.Type = T.self, for entry: Int, make: () -> T) -> T {
    let key = Key(entry: entry, type: ObjectIdentifier(type))
    if let object = objects[key] as? T { return object }
    let object = make()
    objects[key] = object
    return object
  }

  /// How many objects the store holds, for the tests.
  var count: Int { objects.count }

  /// Drops the objects of the entries not in `entries`.
  func keep(_ entries: Set<Int>) {
    for (key, object) in objects where !entries.contains(key.entry) {
      objects.removeValue(forKey: key)
      (object as? BaseViewModel)?.clear()
    }
  }
}
