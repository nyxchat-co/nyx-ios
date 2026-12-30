import FeatureLock
import Foundation
import NyxData
import NyxDomain
import NyxNetwork
import NyxOnion
import NyxPersistence
import NyxPush
import NyxPushCore
import NyxShareCore
import NyxTestSupport
import os

@testable import NyxAppCore

/// The real app container over a platform of fakes: a directory of its own, the push keys in
/// memory, a notification center that shows nothing, a process lifecycle the test drives, which
/// the socket's liveness monitor follows too, and no mediator, so nothing dials. The Keychain
/// stores are the real ones, in a group of the tests.
@MainActor
struct ContainerHarness {
  let directory: URL
  let lifecycle = FakeProcessLifecycle()
  let backgroundStore = InMemoryAppLockBackgroundStore()
  let protectedData = FakeProtectedData()
  let notificationCenter = QuietNotificationCenter()
  let remoteNotifications = UnregisteredRemoteNotifications()
  let platform: AppPlatform
  let container: AppContainer

  /// Every container made, kept for the process: the tasks a test starts outlive it and reach
  /// the container through unowned references, as the app's live as long as its process.
  private static var kept: [AppContainer] = []

  init(routeStore: MediatorRouteStore = .chosen()) throws {
    directory = FileManager.default.temporaryDirectory
      .appending(path: "NyxAppCoreTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    platform = AppPlatform(
      appIdentifierPrefix: "",
      keychainAccessGroup: "com.nyx.nyxchat.tests",
      endpoint: nil,
      onionHosts: .none,
      applicationSupportDirectory: directory,
      shareInbox: ShareInbox(
        baseDirectory: directory.appending(path: "group", directoryHint: .isDirectory)),
      pushStateStore: PushStateStore(baseDirectory: directory),
      pushKeyStore: InMemoryPushKeyStore(),
      notificationCenter: notificationCenter,
      storageSettings: StoragePreferences(
        defaults: UserDefaults(suiteName: "NyxAppCoreTests-\(UUID().uuidString)")),
      processLifecycle: lifecycle,
      livenessLifecycle: ProcessLivenessLifecycle(lifecycle: lifecycle),
      appLockBackgroundStore: backgroundStore,
      protectedData: protectedData,
      visibility: FakeAppVisibility(visible: true),
      displayLongSide: 2868,
      remoteNotificationRegistration: { [remoteNotifications] in remoteNotifications })
    container = AppContainer(platform: platform)
    // The Keychain of an unsigned test host refuses every item, and a route choice that cannot be
    // read is Tor, which no dial of a test may take
    _ = container.singles.value("mediatorRouteStore") { routeStore }
    Self.kept.append(container)
  }

  /// The database a finished setup left behind. A PIN opens it and never makes one, so a test that
  /// logs in makes it first. It is the test host's one file, not one under `directory`: it may be
  /// there from an earlier run, or not at all on a new simulator. Made once in a process: a second
  /// open could meet a login of another suite on the same file.
  func makeDatabase() throws {
    try Self.database.get()
  }

  private static let database = Result {
    let gate = KeyGate()
    defer { gate.close() }
    gate.load(.testKeys())
    try gate.open()
    try NyxDatabase.open(passphraseProvider: gate).close()
  }
}

/// The device's protected data: a test locks and unlocks the device.
@MainActor
final class FakeProtectedData: ProtectedDataSource {
  private(set) var isAvailable = true
  private var observers: [@MainActor @Sendable (Bool) -> Void] = []

  func observe(_ onChange: @escaping @MainActor @Sendable (Bool) -> Void) {
    observers.append(onChange)
  }

  func change(available: Bool) {
    isAvailable = available
    for observer in observers { observer(available) }
  }
}

/// The liveness monitor's lifecycle over a process lifecycle the test drives: each return to the
/// foreground is `.start` and each trip to the background `.stop`, with no background time to run
/// out, which needs `UIApplication`.
struct ProcessLivenessLifecycle: AppLifecycleSource {
  let lifecycle: FakeProcessLifecycle

  func observe(_ onEvent: @escaping @Sendable (AppLifecycleEvent) -> Void) {
    lifecycle.observe { inForeground in onEvent(inForeground ? .start : .stop) }
  }
}

/// A notification center where nothing is allowed and nothing shows unless the test says so, and the
/// user declines the permission dialog. It counts what reached it, and keeps what was set for a
/// date.
final class QuietNotificationCenter: UserNotificationCenter {
  private struct State {
    var added = 0
    var authorizationRequests = 0
    var settings = NotificationSettingsSnapshot(authorization: .denied, alertsEnabled: false)
    var scheduled: [ScheduledNotification] = []
    var removed: [[String]] = []
    var delivered: [DeliveredNotification] = []
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  /// How many notifications were added.
  var addedCount: Int { state.withLock { $0.added } }

  /// What `settings()` answers.
  var allowed: Bool {
    get { state.withLock { $0.settings.showsNotifications } }
    set {
      state.withLock {
        $0.settings = NotificationSettingsSnapshot(
          authorization: newValue ? .authorized : .denied, alertsEnabled: newValue)
      }
    }
  }

  /// The notifications waiting for their time, one per identifier.
  var scheduled: [ScheduledNotification] { state.withLock { $0.scheduled } }

  /// The notifications on screen.
  var delivered: [DeliveredNotification] {
    get { state.withLock { $0.delivered } }
    set { state.withLock { $0.delivered = newValue } }
  }

  /// The identifiers of each removal, in order.
  var removed: [[String]] { state.withLock { $0.removed } }

  /// How many times the permission dialog was raised.
  var authorizationRequests: Int { state.withLock { $0.authorizationRequests } }

  func settings() async -> NotificationSettingsSnapshot {
    state.withLock { $0.settings }
  }

  func add(_ notification: LocalNotification) async throws {
    state.withLock { $0.added += 1 }
  }

  func schedule(_ notification: ScheduledNotification) async throws {
    state.withLock { state in
      state.scheduled.removeAll { $0.identifier == notification.identifier }
      state.scheduled.append(notification)
    }
  }

  func pendingIdentifiers() async -> [String] {
    state.withLock { $0.scheduled.map(\.identifier) }
  }

  func deliveredNotifications() async -> [DeliveredNotification] { delivered }

  func removeNotifications(withIdentifiers identifiers: [String]) {
    state.withLock { state in
      state.delivered.removeAll { identifiers.contains($0.identifier) }
      state.removed.append(identifiers)
      state.scheduled.removeAll { identifiers.contains($0.identifier) }
    }
  }

  func removePendingNotifications(withIdentifiers identifiers: [String]) {
    state.withLock { state in
      state.removed.append(identifiers)
      state.scheduled.removeAll { identifiers.contains($0.identifier) }
    }
  }

  func requestAuthorization() async throws -> Bool {
    state.withLock { $0.authorizationRequests += 1 }
    return false
  }
}

/// The remote notification registration of an install that never registers. It counts the
/// requests to register, each of which would ask APNs for a token.
@MainActor
final class UnregisteredRemoteNotifications: RemoteNotificationRegistration {
  private(set) var registerCalls = 0

  var isRegisteredForRemoteNotifications: Bool { false }

  func registerForRemoteNotifications() {
    registerCalls += 1
  }

  private(set) var unregisterCalls = 0

  func unregisterForRemoteNotifications() {
    unregisterCalls += 1
  }
}
