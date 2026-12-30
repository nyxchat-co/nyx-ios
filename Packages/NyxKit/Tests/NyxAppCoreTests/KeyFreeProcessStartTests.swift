import FeatureLock
import Foundation
import NyxDomain
import NyxNetwork
import NyxTestSupport
import Testing

@testable import NyxAppCore

/// nyx-android's `KeyFreeProcessStartTest`: a process start with no PIN is key-free
/// (`docs/protocols/push.md`). The real container, with every member the start builds, opens
/// no Navia and no database and asks for no key, however the process comes and goes. The counters
/// of the key gate are the evidence.
///
/// The process start is the app delegate's: the members its background tasks' registration builds,
/// then `AppContainer.startProcess()` itself, the socket's liveness monitor following the
/// harness's lifecycle in place of `UIApplication`'s. The login screen's part is the shell's start:
/// the start destination, the modal host and the banner. The wakes themselves are the notification
/// service extension's, whose key-free start `NSEKeyFreeTests` pins; the app's part of a push is
/// the token.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct KeyFreeProcessStartTests {
  @Test("a process start with no PIN opens no Navia and builds no database")
  func processStart() async throws {
    // Given - the container of a returning user's process
    let harness = try ContainerHarness()
    let container = harness.container
    container.authenticationStateManager.setSetupCompletedState(true)

    // When - the process starts as the app delegate starts it, the background tasks' launch
    // handlers first, and the login screen with it
    _ = container.transferWorker
    _ = container.userTransferJobService
    container.startProcess()
    let shell = AppShell(container: container)
    shell.start()
    #expect(await waitUntil { shell.navigationViewModel.startDestination != nil })
    // The app lock, the socket's liveness monitor, the alerts, the presence check and the whistle
    // links' visibility follow the lifecycle
    #expect(harness.lifecycle.observerCount == 5)

    // ...and the app comes and goes, still before any PIN, the last trip long enough to lock
    harness.lifecycle.foreground()
    harness.lifecycle.background()
    harness.backgroundStore.save(.distantPast)
    harness.lifecycle.foreground()
    await settle()

    // Then - the gate was never asked, so nothing even tried
    for site in KeyGate.Site.allCases {
      #expect(container.keyGate.checkCount(site) == 0, "\(site) checked before any PIN")
    }
    #expect(container.keyGate.refusalCount() == 0)
    #expect(!container.isSessionOpened)
  }

  @Test(
    "the unlock or the foreground gives the screens the choices a locked launch could not read",
    arguments: [true, false])
  func lockedLaunchRereadsTheChoices(byUnlock: Bool) async throws {
    let preferences = FlakyAutoDownloadPreferences()
    preferences.values = [
      ThemeModeStore.key: ThemeMode.light.rawValue, ScreenSecurityStore.key: "false",
      MediatorRouteStore.keyPrivacyLevel: PrivacyLevel.standard.rawValue,
    ]
    for key in preferences.values.keys { preferences.unreadable(key) }
    let theme = ThemeModeStore(preferences: preferences)
    let security = ScreenSecurityStore(preferences: preferences)
    let route = MediatorRouteStore(preferences: preferences)
    let harness = try ContainerHarness(routeStore: route)
    let container = harness.container
    _ = container.singles.value("themeModeStore") { theme }
    _ = container.singles.value("screenSecurityStore") { security }
    container.startProcess()
    var themes = theme.observe().makeAsyncIterator()
    var securities = security.observe().makeAsyncIterator()
    var levels = route.observePrivacyLevel().makeAsyncIterator()
    #expect(await themes.next() == .dark)
    #expect(await securities.next() == true)
    #expect(await levels.next() == .maximum)

    for key in preferences.values.keys { preferences.readable(key) }
    if byUnlock {
      harness.protectedData.change(available: true)
    } else {
      harness.lifecycle.foreground()
    }

    #expect(await themes.next() == .light)
    #expect(await securities.next() == false)
    #expect(await levels.next() == .standard)
  }

  @Test("the login screen's view model builds no session, and the runs wait for the unlock")
  func loginScreenBuildsNoSession() async throws {
    // Given - the container of a returning user, before any PIN
    let harness = try ContainerHarness()
    let container = harness.container
    container.authenticationStateManager.setSetupCompletedState(true)
    let shell = AppShell(container: container)
    shell.start()

    // When - the login screen makes its view model
    let login = BackStackEntry(id: 1, route: Destinations.login, destination: .login)
    _ = shell.logInViewModel(login)
    await settle()

    // Then - neither the device transfer nor the backup write was made, and the gate was never
    // asked: the handle of the database the recovery holds is not an open database
    #expect(!container.singles.isBuilt("sendTransferRun"))
    #expect(!container.singles.isBuilt("backupWriteRun"))
    for site in KeyGate.Site.allCases {
      #expect(container.keyGate.checkCount(site) == 0, "\(site) checked before any PIN")
    }
  }

  @Test("the display-name screen's view model builds no session before setup completes")
  func aboutYouBuildsNoSession() async throws {
    // Given - the container of a new user, before any PIN
    let harness = try ContainerHarness()
    let container = harness.container
    let shell = AppShell(container: container)
    shell.start()

    // When - the display-name screen makes its view model, with the picture use case behind a closure
    let entry = BackStackEntry(id: 1, route: Destinations.aboutYou, destination: .aboutYou)
    _ = shell.aboutYouViewModel(entry)
    await settle()

    // Then - no session, so no database, and the gate was never asked
    #expect(!container.isSessionOpened)
    for site in KeyGate.Site.allCases {
      #expect(container.keyGate.checkCount(site) == 0, "\(site) checked before any PIN")
    }
  }

  @Test("stopping the device work of a locked phone builds no run and no session")
  func stopDeviceWorkBuildsNothing() async throws {
    // Given - the container of a returning user, before any PIN
    let harness = try ContainerHarness()
    let container = harness.container

    // When - a wipe or a logout stops the device work
    await container.stopDeviceWork()

    // Then - no run was made for it, and no database
    #expect(!container.singles.isBuilt("sendTransferRun"))
    #expect(!container.singles.isBuilt("backupWriteRun"))
    #expect(!container.isSessionOpened)
  }

  @Test("the first key use comes after the PIN, through an open gate")
  func firstKeyUseAfterThePin() async throws {
    // Given - the login screen of a returning user
    let harness = try ContainerHarness()
    try harness.makeDatabase()
    let container = harness.container
    container.authenticationStateManager.setSetupCompletedState(true)
    await settle()
    #expect(container.keyGate.checkCount(.naviaOpen) == 0)

    // When - the PIN, whose unlock loaded the keys
    container.keyGate.load(.testKeys())
    try await container.authenticationStateManager.onLoginSuccess()

    // Then - the session's database and Navia opened through the gate, and nothing was refused.
    // Navia's open checks the gate itself and then reads the seed, which checks it again
    let keyGate = container.keyGate
    #expect(await waitUntil { keyGate.checkCount(.naviaOpen) == 2 })
    #expect(keyGate.checkCount(.databasePassphrase) == 1)
    await settle()
    #expect(keyGate.checkCount(.naviaOpen) == 2)
    #expect(keyGate.checkCount(.databasePassphrase) == 1)
    #expect(keyGate.refusalCount() == 0)
  }

  @Test("a token and the notifier open no Navia and build no database")
  func pushStart() async throws {
    // Given - the container of a returning user before any PIN
    let harness = try ContainerHarness()
    let container = harness.container
    container.authenticationStateManager.setSetupCompletedState(true)

    // When - APNs hands over a token nobody waits for, and the notifier is asked to post and clear
    container.apnsTokenClient.didRegisterForRemoteNotifications(deviceToken: Data([1, 2, 3]))
    container.incomingNotifier.notifyWake([.chat])
    container.incomingNotifier.forgetAlerts()
    await settle()

    // Then - the token is recorded, and nothing asked the gate
    #expect(container.platform.pushStateStore.read().token == "010203")
    for site in KeyGate.Site.allCases {
      #expect(container.keyGate.checkCount(site) == 0, "\(site) checked before any PIN")
    }
    #expect(container.keyGate.refusalCount() == 0)
    #expect(!container.isSessionOpened)
  }

  /// Lets the tasks the calls started run: Kotlin's `advanceUntilIdle()` for real threads.
  private func settle() async {
    for _ in 0..<200 { await Task.yield() }
  }
}
