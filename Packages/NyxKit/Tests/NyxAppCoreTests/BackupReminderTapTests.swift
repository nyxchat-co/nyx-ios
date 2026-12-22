import Foundation
import NyxFoundation
import NyxNetwork
import NyxProtocol
import NyxPush
import NyxShareCore
import NyxTestSupport
import Testing
import os

@testable import NyxAppCore
@testable import NyxDomain
@testable import NyxSecurity

/// What the composition root adds for the backup reminder: a tap on it, which opens Create backup
/// once the session is open, and the plan the container hands the storage work. nyx-android's
/// `BackupReminderActivity` (the trampoline) and the effect of `MainScreen` have no tests; these
/// are iOS's, over the real shell and container, and `docs/parity.md` (Storage, Backup reminder)
/// names them.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct BackupReminderTapTests {
  private let clock = ManualClock(wallMillis: 0)
  private let requests: PendingBackupRequestStore
  private let harness: ContainerHarness
  private let shell: AppShell

  /// A shell over a container whose pending-request store reads the test's clock, started on the
  /// login screen of a returning user.
  init() throws {
    harness = try ContainerHarness()
    let requests = PendingBackupRequestStore(clock: clock)
    _ = harness.container.singles.value("pendingBackupRequestStore") { requests }
    self.requests = requests
    shell = AppShell(container: harness.container)
    shell.router.setStartDestination(Destinations.login)
    shell.start()
  }

  private var routes: [String] { shell.router.stack?.routes ?? [] }

  private func unlock() async {
    shell.container.navigationHandler.send(ScreenNavigation.loginSucceeded)
    #expect(await waitUntil { routes == [Destinations.home] })
  }

  private func awaitingNow() async -> Bool {
    var iterator = requests.awaiting.makeAsyncIterator()
    return await iterator.next() ?? false
  }

  // MARK: - The tap

  @Test("a tap on the reminder leaves the request and routes nothing itself")
  func tapLeavesTheRequest() async {
    let handled = shell.handleNotificationTap(
      categoryIdentifier: BackupReminderNotifierImpl.categoryIdentifier, userInfo: [:])

    #expect(handled)
    #expect(await awaitingNow())
    #expect(routes == [Destinations.login], "nothing opens under the lock")
    #expect(shell.notificationRouteHandler.tabRequest == nil)
  }

  @Test("a tap on any other category routes by its kind and leaves no request")
  func otherTapRoutesByKind() async {
    let handled = shell.handleNotificationTap(
      categoryIdentifier: "", userInfo: localTap(.whistle))

    #expect(handled)
    #expect(await !awaitingNow())
    #expect(shell.notificationRouteHandler.tabRequest == .whistles)
  }

  @Test("a tap whose userInfo only claims to be the reminder's opens nothing")
  func forgedUserInfo() async {
    let handled = shell.handleNotificationTap(
      categoryIdentifier: "com.example.other",
      userInfo: ["category": BackupReminderNotifierImpl.categoryIdentifier, "route": "backup"])

    #expect(!handled)
    #expect(await !awaitingNow())
  }

  @Test("a tap on the reminder of a note asks for its chat and leaves no backup request")
  func noteReminderTap() async {
    let handled = shell.handleNotificationTap(
      categoryIdentifier: NoteReminderSchedulerImpl.categoryIdentifier,
      userInfo: [
        NoteReminderSchedulerImpl.conversationKey: "note",
        NoteReminderSchedulerImpl.messageKey: "n1",
      ])

    #expect(handled)
    #expect(await !awaitingNow())
    #expect(shell.notificationRouteHandler.reminderRequest?.messageId == "n1")
    #expect(routes == [Destinations.login], "nothing opens under the lock")
  }

  @Test("a tap on a notification of no category is a plain launch")
  func plainTap() async {
    #expect(!shell.handleNotificationTap(categoryIdentifier: "", userInfo: [:]))
    #expect(await !awaitingNow())
  }

  @Test("the delegate hands the shell the category the reminder is posted with")
  func categoryIsTheNotifiersOwn() {
    #expect(BackupReminderNotifierImpl.categoryIdentifier == "com.nyx.nyxchat.backup-reminder")
  }

  // MARK: - Opening Create backup

  @Test("a tap before the PIN opens Create backup once the session is open, and only once")
  func opensAfterThePin() async {
    shell.handleBackupReminderTap()
    #expect(routes == [Destinations.login])

    await unlock()
    let following = Task { await shell.openBackupWhenRequested() }
    defer { following.cancel() }

    #expect(await waitUntil { routes == [Destinations.home, Destinations.backupCreate] })
    #expect(await !awaitingNow(), "the request was claimed")
  }

  @Test("a tap on the open app opens Create backup at once")
  func opensAtOnce() async {
    await unlock()
    let following = Task { await shell.openBackupWhenRequested() }
    defer { following.cancel() }
    #expect(await waitUntil { requests.readerCount == 1 })

    shell.handleBackupReminderTap()

    #expect(await waitUntil { routes == [Destinations.home, Destinations.backupCreate] })
  }

  @Test("the event that opens Create backup is single top, as Android's")
  func singleTop() {
    #expect(
      ScreenNavigation.createBackup
        == .navigate(route: Destinations.backupCreate, options: NavOptions(launchSingleTop: true)))
  }
}

/// The storage work's scheduler over the container: it plans the reminder, over the settings the
/// wipe clears, through the notification center of the platform.
@MainActor
@Suite(.serialized, .timeLimit(.minutes(1)))
struct BackupReminderWiringTests {
  private let harness: ContainerHarness

  init() throws {
    harness = try ContainerHarness()
  }

  private var container: AppContainer { harness.container }
  private var center: QuietNotificationCenter { harness.notificationCenter }

  @Test("refreshing the storage work sets the reminder for one interval after the start")
  func refreshSetsTheReminder() async {
    center.allowed = true
    let start = container.systemClock.currentTimeMillis - 5 * 24 * 60 * 60 * 1_000
    container.storageSettings.setStartedAt(start)

    container.storageWorkScheduler.refresh()

    #expect(await waitUntil { center.scheduled.count == 1 })
    #expect(center.scheduled.first?.identifier == BackupReminderNotifierImpl.identifier)
    #expect(
      center.scheduled.first?.fireDate
        == Date(timeIntervalSince1970: Double(start + 30 * 86_400_000) / 1_000))
    #expect(center.authorizationRequests == 0, "the reminder never raises the permission dialog")
  }

  @Test("choosing off takes the reminder back")
  func offTakesItBack() async {
    center.allowed = true
    container.storageSettings.setStartedAt(container.systemClock.currentTimeMillis)
    container.storageWorkScheduler.refresh()
    #expect(await waitUntil { center.scheduled.count == 1 })

    SetBackupReminderIntervalUseCase(
      settings: container.storageSettings, clock: container.systemClock,
      scheduler: container.storageWorkScheduler)(.off)

    #expect(await waitUntil { center.scheduled.isEmpty })
  }

  @Test("the container's wipe clears the storage settings and takes the reminder back")
  func wipeTakesItBack() async throws {
    center.allowed = true
    container.storageSettings.setStartedAt(container.systemClock.currentTimeMillis)
    container.storageWorkScheduler.refresh()
    #expect(await waitUntil { center.scheduled.count == 1 })

    try await container.makeDeviceWipe(installReset: Self.harmlessReset()).wipe()

    #expect(await waitUntil { center.scheduled.isEmpty })
    #expect(container.storageSettings.startedAt() == nil)
  }

  @Test("the container's wipe takes every reminder on a note back")
  func wipeTakesTheNoteRemindersBack() async throws {
    center.allowed = true
    await container.noteReminderScheduler.replaceAll([
      ScheduledNoteReminder(
        messageId: "n1", conversationId: "note",
        plan: ReminderPlan(fireAt: 1_900_000_000_000, repeats: .none), silent: false)
    ])
    #expect(center.scheduled.count == 1)

    try await container.makeDeviceWipe(installReset: Self.harmlessReset()).wipe()

    #expect(center.scheduled.isEmpty)
  }

  @Test("the container's wipe, a duress PIN's too, erases a staged share so no picker follows")
  func wipeErasesTheStagedShare() async throws {
    let inbox = try #require(container.shareInbox)
    try inbox.stage(text: "waiting", files: [])

    try await container.makeDeviceWipe(installReset: Self.harmlessReset()).wipe()

    #expect(inbox.claim() == nil)
    #expect(!container.pendingShareStore.isAwaitingTarget)
  }

  @Test("the container's wipe lets the superseded flag go once the erase is done")
  func wipeResetsTheSupersededFlag() async throws {
    container.accountSupersededRepository.markSuperseded()

    try await container.makeDeviceWipe(installReset: Self.harmlessReset()).wipe()

    #expect(!container.accountSupersededRepository.isSuperseded)
  }

  @Test("the container's wipe drops the erased account's PIN attempts from memory")
  func wipeForgetsThePinAttempts() async throws {
    // The Keychain of an unsigned test host refuses every item, so the preferences are over a store
    // of memory
    let keychain = MemoryKeychain()
    let preferences = SecurePreferences(keychain: keychain)
    _ = container.singles.value("securePreferences") { preferences }
    try preferences.setPinAttemptInfo(
      PinAttemptRecord(
        totalFailedAttempts: 5, lockoutEndElapsedMs: 90_000, lockoutDurationMs: 60_000,
        bootId: "boot"))
    // The install reset empties the Keychain through instances of its own, so this one's record in
    // memory is the only copy left
    try SecurePreferences(keychain: keychain).clearUserData()
    #expect(try preferences.currentPinAttemptInfo() != nil)

    try await container.makeDeviceWipe(installReset: Self.harmlessReset()).wipe()

    #expect(try preferences.currentPinAttemptInfo() == nil)
  }

  @Test("the container's wipe leaves the next account with no privacy level chosen")
  func wipeResetsTheRoute() async throws {
    container.mediatorRouteStore.setLevel(.tor)
    #expect(container.mediatorRouteStore.isTor)

    try await container.makeDeviceWipe(installReset: Self.harmlessReset()).wipe()

    #expect(!container.mediatorRouteStore.isLevelChosen)
    #expect(container.mediatorRouteStore.privacyLevel == .maximum)
  }

  @Test("the container's wipe takes the palette choice back to the default")
  func wipeResetsTheThemeMode() async throws {
    _ = container.singles.value("securePreferences") {
      SecurePreferences(keychain: MemoryKeychain())
    }
    try container.themeModeStore.set(.light)

    try await container.makeDeviceWipe(installReset: Self.harmlessReset()).wipe()

    #expect(container.themeModeStore.mode == ThemeMode.default)
  }

  @Test("the container's wipe lets the next account advertise after the account delete")
  func wipeLetsTheNextAccountAdvertise() async throws {
    // The delete stops every advertise; with no socket, a change of no attributes goes through
    // as nothing to send once they may go out again. Navia is closed here, so the container's own
    // advertiser would take every DID for a mailbox and send nothing either way
    let container = container
    let advertiser = container.singles.value("mediatorAuthAdvertiser") {
      MediatorAuthAdvertiser(
        controlClient: container.mediatorControlClient, ringAuthority: container.naviaManager,
        attributes: {
          SessionReceiveDidAttributes(reader: { container.session().receiveDidAttributesReader })
        },
        pushAllowed: { nil })
    }
    container.accountCloseChannel.stopAdvertising(true)
    guard case .error = try await advertiser.advertise("did:peer:old", request: .changed) else {
      Issue.record("an advertise went out during the delete")
      return
    }

    try await container.makeDeviceWipe(installReset: Self.harmlessReset()).wipe()

    guard case .success = try await advertiser.advertise("did:peer:new", request: .changed) else {
      Issue.record("the next account's advertise was refused")
      return
    }
  }

  @Test("the container's wipe keeps the superseded flag when the erase fails, for the retry")
  func failedWipeKeepsTheSupersededFlag() async {
    container.accountSupersededRepository.markSuperseded()

    await #expect(throws: (any Error).self) {
      try await container.makeDeviceWipe(installReset: Self.failingReset()).wipe()
    }

    #expect(container.accountSupersededRepository.isSuperseded)
  }

  @Test("the container's wipe keeps Tor on when the erase fails, for the retry")
  func failedWipeKeepsTheRoute() async {
    container.mediatorRouteStore.setLevel(.tor)

    await #expect(throws: (any Error).self) {
      try await container.makeDeviceWipe(installReset: Self.failingReset()).wipe()
    }

    #expect(container.mediatorRouteStore.isTor)
  }

  /// An erase that touches no Keychain item and no file of the test host.
  private static func harmlessReset() -> InstallReset {
    InstallReset(
      stores: [], marker: UntouchedMarker(), containerStores: UntouchedStores(failing: false),
      setupFlag: { false })
  }

  /// An erase whose removal of the container's stores fails.
  private static func failingReset() -> InstallReset {
    InstallReset(
      stores: [], marker: UntouchedMarker(), containerStores: UntouchedStores(failing: true),
      setupFlag: { false })
  }

  @Test("no reminder is set while notifications are not allowed")
  func notAllowed() async {
    container.storageSettings.setStartedAt(container.systemClock.currentTimeMillis)

    container.storageWorkScheduler.refresh()
    await container.backupReminderPlanner.idle()

    #expect(center.scheduled.isEmpty)
    #expect(center.authorizationRequests == 0)
  }

  @Test("the container hands the same planner, scheduler and settings to every screen")
  func oneOfEach() {
    #expect(container.backupReminderPlanner === container.backupReminderPlanner)
    #expect(container.storageWorkScheduler === container.storageWorkScheduler)
    #expect(container.storageSettings === harness.platform.storageSettings)
    #expect(container.pendingBackupRequestStore === container.pendingBackupRequestStore)
  }
}

private struct UntouchedMarker: InstallMarking {
  func exists() -> Bool { false }
  func create() throws {}
  func remove() throws {}
}

private struct UntouchedStores: ContainerStores {
  struct Refused: Error {}

  let failing: Bool

  func hasVault() -> Bool { false }
  func hasDatabaseStore() -> Bool { false }
  func deleteAll() throws { if failing { throw Refused() } }
}

final class MemoryKeychain: KeychainStoring {
  private let items = OSAllocatedUnfairLock(initialState: [String: Data]())

  func read(account: String) throws -> Data? { items.withLock { $0[account] } }

  func add(_ value: Data, account: String) throws -> Bool {
    items.withLock { items in
      guard items[account] == nil else { return false }
      items[account] = value
      return true
    }
  }

  func write(_ value: Data, account: String) throws { items.withLock { $0[account] = value } }
  func delete(account: String) throws { items.withLock { $0[account] = nil } }
  func deleteAll() throws { items.withLock { $0.removeAll() } }
}
