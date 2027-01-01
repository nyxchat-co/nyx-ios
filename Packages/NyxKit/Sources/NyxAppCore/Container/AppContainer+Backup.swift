import BackgroundTasks
import FeatureBackup
import Foundation
import NyxAttachments
import NyxBackup
import NyxData
import NyxDeviceTransfer
import NyxDomain
import NyxFoundation
import NyxNetwork
import NyxPersistence
import NyxPushCore
import NyxSecurity
import NyxShareCore
import UIKit
import UserNotifications

/// The backup file, the phone-to-phone transfer and the erase of the phone: what nyx-android's
/// `BackupModule`, `TransferModule` and `DeviceWipeImpl` provide.
///
/// Like the rest of the container, nothing here derives a key or opens a database when it is made:
/// the archive reaches the session's database through closures that run inside a backup, a restore
/// or a recovery.
extension AppContainer {
  /// The folder a restore stages its media and keeps its journal in.
  static let backupStagingDirectoryName = "backup_staging"

  /// The work that holds the app lock off: one for the app, which the screens that run a backup or
  /// a transfer and the app lock's observer share.
  public var backupWorkHold: BackupWorkHold { single { BackupWorkHold() } }

  /// The write of the backup file, which the lock's clearing of the screens does not stop.
  @MainActor public var backupWriteRun: BackupWriteRun {
    single {
      BackupWriteRun(
        createBackup: CreateBackupUseCase(
          archive: backupArchive, reminder: storageSettings, clock: systemClock,
          scheduler: storageWorkScheduler),
        foreground: transferForeground, workHold: backupWorkHold, globalErrorHandler: errorHandler)
    }
  }

  /// The old phone's transfer, which the lock's clearing of the screens does not stop.
  @MainActor public var sendTransferRun: SendTransferRun {
    single {
      SendTransferRun(
        sessions: transferSessions, sendArchive: SendTransferArchiveUseCase(archive: backupArchive),
        retireDevice: retireDevice(), qrRenderer: qrCodeRenderer, socketHold: socketHold,
        workHold: backupWorkHold, globalErrorHandler: errorHandler)
    }
  }

  /// Where the user chose to go on Welcome, and why the last restore failed: in memory only.
  public var restoreFlowStore: RestoreFlowStore { single { RestoreFlowStore() } }

  /// The note that survives the erase of the phone, a file in Application Support next to the
  /// install marker, outside every folder the wipe empties.
  public var erasedNoticeStore: ErasedNoticeStoreImpl {
    single {
      ErasedNoticeStoreImpl(
        file: platform.applicationSupportDirectory.appending(
          path: ErasedNoticeStoreImpl.fileName, directoryHint: .notDirectory))
    }
  }

  /// The mark of a join as a linked device that has not ended, readable before the PIN.
  public var joinMarker: PreferenceJoinMarker {
    PreferenceJoinMarker(preferences: securePreferences)
  }

  public var historyArrival: PreferenceHistoryArrival {
    PreferenceHistoryArrival(preferences: securePreferences)
  }

  /// Brings the history of the account to a linked device, in every open session until it is here.
  public var owedHistory: OwedHistory {
    single {
      OwedHistory(
        fetcher: SessionHistoryFetcher { [unowned self] in session().fetchHistory },
        route: mediatorRouteStore,
        isOwed: { [unowned self] in try await session().owesHistory() },
        observeOpen: { [unowned self] in observeHistoryOpen() },
        waitUntilOpen: { [authentication = authenticationStateManager] in
          try await authentication.waitUntilSessionOpen()
        },
        observeNetwork: { NetworkPathChanges.stream() })
    }
  }

  /// Whether a session is open, unlocked and in no join, then each change.
  private func observeHistoryOpen() -> AsyncStream<Bool> {
    let (stream, continuation) = AsyncStream.makeStream(of: Bool.self)
    let unlocked = authenticationStateManager.observeIsUnlocked()
    let task = Task { [self] in
      var following: Task<Void, Never>?
      for await open in unlocked {
        following?.cancel()
        await following?.value
        following = nil
        guard open else {
          continuation.yield(false)
          continue
        }
        // The session's own objects are asked for only once a session is open
        let progress = session().joinProgress
        if progress.step == .startingOver { await session().joinAccount.settleUnread() }
        let steps = progress.observe()
        following = Task {
          for await step in steps {
            continuation.yield(!step.underway)
          }
        }
      }
      following?.cancel()
    }
    continuation.onTermination = { _ in task.cancel() }
    return stream
  }

  /// Whether a join as a linked device is still to be finished or undone, asked once the key gate
  /// is open. A mark whose join turns out to be complete goes here, so the chats open after it.
  func isJoinPending() async -> Bool {
    do {
      guard try joinMarker.stage() != nil else { return false }
    } catch {
      return true
    }
    return await session().joinAccount.isPending()
  }

  /// The archive over the app's stores, before the database opens for it.
  var backupArchiveImpl: BackupArchiveImpl {
    single {
      BackupArchiveImpl(
        database: session().database, navia: naviaManager, argon2: argon2Kdf,
        fileStore: attachmentFileStore, preferences: securePreferences,
        themeMode: themeModeStore, privacyLevel: mediatorRouteStore,
        raisingLevel: { [unowned self] in await setPrivacyLevel.raising($0) },
        userRepository: userRepository, onboarding: onboardingRepository,
        deviceEpoch: deviceEpochRepository, history: restoredHistory,
        stagingRoot: platform.applicationSupportDirectory.appending(
          path: Self.backupStagingDirectoryName, directoryHint: .isDirectory),
        appVersionCode: Self.appVersionCode())
    }
  }

  /// The archive the screens use: it opens the session's database first, which is not open yet in
  /// a restore during onboarding.
  public var backupArchive: any BackupArchive {
    DatabaseOpeningBackupArchive(archive: backupArchiveImpl, openDatabase: openSessionDatabase)
  }

  /// The recovery of an interrupted restore, which runs right after the PIN is saved and at every
  /// unlock.
  public var recoverInterruptedRestore: RecoverInterruptedRestoreUseCase {
    RecoverInterruptedRestoreUseCase(
      recovery: DatabaseOpeningRestoreRecovery(
        recovery: backupArchiveImpl.recovery, openDatabase: openSessionDatabase))
  }

  /// The session's database, opened: `openForSession()` does nothing when it is open already.
  var openSessionDatabase: @Sendable () async throws -> Void {
    { [unowned self] in try await session().database.openForSession() }
  }

  /// The app's build number, `CFBundleVersion`, which the backup's manifest records.
  static func appVersionCode(bundle: Bundle = .main) -> Int {
    appVersionCode(from: bundle.object(forInfoDictionaryKey: "CFBundleVersion"))
  }

  /// The build number `buildNumber` (a bundle's `CFBundleVersion`) says: zero when it is not a
  /// string of digits.
  static func appVersionCode(from buildNumber: Any?) -> Int {
    (buildNumber as? String).flatMap { Int($0) } ?? 0
  }

  /// Shows the finished backup file in the document picker, over the key window once nothing over
  /// it is coming or going.
  @MainActor var backupDocumentPresenter: SettledDocumentExportPresenter {
    single {
      let host: () -> UIViewController? = { PresentationSettle.keyWindowRoot() }
      return SettledDocumentExportPresenter(
        presenter: DocumentPickerPresenter(host: host),
        settle: { await PresentationSettle.wait(over: host) })
    }
  }

  // MARK: - Transfer

  /// The screen kept on and the background task a backup or a transfer holds.
  public var transferForeground: TransferForegroundHold {
    single { TransferForegroundHold(keeper: UIKitForegroundKeeper()) }
  }

  /// The two sides of a transfer. A session holds the foreground from the moment it is made until
  /// it ends, as Android's `TransferSessionsImpl` starts and stops its foreground service. The
  /// system ending the background time has nothing to cancel here: the connection is lost with the
  /// suspended app, and the session ends with it.
  public var transferSessions: TransferSessionsImpl {
    single { Self.transferSessions(foreground: transferForeground) }
  }

  /// The sessions that hold `foreground` for as long as each one lasts.
  static func transferSessions(foreground: any TransferForeground) -> TransferSessionsImpl {
    TransferSessionsImpl(
      onStart: { sending in foreground.start(sending: sending, onExpiry: {}) },
      onFinished: { foreground.stop() })
  }

  /// Holds the mediator socket down for a transfer, and brings it back.
  public var socketHold: SocketHoldImpl {
    single { SocketHoldImpl(manager: webSocketManager, receipts: deliveredReceipts) }
  }

  // MARK: - Erasing the phone

  /// What the wipe empties and keeps: the attachment files, the temp files, the picked copies, the
  /// directory's cache and the restore's staging. The notice sits beside them, not in them.
  var wipedDirectories: [URL] {
    ["attachments", "tmp", "picks", "directory", Self.backupStagingDirectoryName].map {
      platform.applicationSupportDirectory.appending(path: $0, directoryHint: .isDirectory)
    }
  }

  /// What the wipe removes whole. The install marker is not among it: without it the next launch
  /// would erase once more, and a launch on a locked phone, whose Keychain refuses that, would not
  /// start.
  var wipedLeftovers: [URL] {
    ["notifications", "diag", FilePushAllowedMirror.fileName].map {
      platform.applicationSupportDirectory.appending(path: $0)
    } + [platform.pushStateStore.installMarkerURL]
  }

  var deviceWipe: DeviceWipeImpl {
    // The wipe erases the push keys and state itself (`eraseKeys`), so its reset has no extra
    single {
      makeDeviceWipe(
        installReset: InstallReset(accessGroup: platform.keychainAccessGroup, alsoErasing: {}))
    }
  }

  /// What follows a duress PIN: the erase of this phone with no logout, no network call and no
  /// note, ending on Welcome.
  var duressWipe: DuressWipe {
    single {
      DuressWipe(
        keyGate: keyGate, authState: authenticationStateManager, traces: deviceTraces,
        wipe: deviceWipe, routing: WelcomeRouting(navigationHandler: navigationHandler))
    }
  }

  var deviceTraces: SystemDeviceTraces {
    SystemDeviceTraces(stopPushes: { [unowned self] in stopPushes() })
  }

  /// Tells the system that this install takes no more pushes, of either kind. The next account
  /// registers again: with APNs at its first registration, with PushKit once its level is known.
  @MainActor func stopPushes() {
    mediatorRouteStore.withdrawPushDecision()
    remoteNotificationRegistration.unregisterForRemoteNotifications()
    if singles.isBuilt("voipPushRegistry") { voipPushRegistry.setAllowed(false) }
  }

  /// Ends a running device transfer and backup write and waits for them to stop: a logout, a wipe
  /// or a duress PIN erases what they work on. The codes that wait for a subscription are the
  /// account's too, and so is what the call engine knows of its rings.
  ///
  /// A run nobody started is not built for this: the wipe of a locked phone, a duress PIN or a
  /// logout from the lock screen must not build the session's graph just to stop nothing.
  @MainActor func stopDeviceWork() async {
    unpaidCodeStore.clear()
    if singles.isBuilt("callController") { await callController.forgetRings() }
    // The rings first: the one that waits for its start is shown by the answers
    if singles.isBuilt("groupRings") { await groupRings.forget() }
    if singles.isBuilt("groupCallAnswer") { await groupCallAnswer.forget() }
    if singles.isBuilt("owedHistory") { await owedHistory.stopForErase() }
    if singles.isBuilt("sendTransferRun") { await sendTransferRun.stopForErase() }
    if singles.isBuilt("backupWriteRun") { await backupWriteRun.stopForErase() }
  }

  /// Stops what follows the wake log and forgets the wake keys, before any directory is emptied: a
  /// page that lands meanwhile finds no key to match, and nothing writes the keys back. The Tor
  /// holds go with the controller's wipe after it.
  @MainActor func stopWakeStateForWipe() async {
    if singles.isBuilt("mailboxMaintenance") { await mailboxMaintenance.onSessionClosed() }
    wakeTagStore.clear()
  }

  /// The wipe over `installReset`, which a test replaces so it erases no Keychain.
  func makeDeviceWipe(installReset: InstallReset) -> DeviceWipeImpl {
    let platform = platform
    let superseded = accountSupersededRepository
    let storage = storageSettings
    let storageWork = storageWorkScheduler
    let preferences = securePreferences
    let security = securityPreferences
    let route = mediatorRouteStore
    let themeMode = themeModeStore
    let doubleTap = doubleTapStore
    let messageTextSize = messageTextSizeStore
    let screenSecurity = screenSecurityStore
    let presenceState = presenceStateStore
    let wakeStore = wakeTagStore
    let wakeRefresh = wakeRefreshScheduler
    let shareInbox = shareInbox
    let diagLog = diagLog
    return DeviceWipeImpl(
      closeStores: { [unowned self] in
        // What the share extension staged is erased with the phone, and so is its notification,
        // so a duress PIN offers no picker and leaves nothing to take
        shareInbox?.discardAll()
        ShareHandoff().withdraw()
        await stopDeviceWork()
        // The wake stream, the scheduler and the mailbox links stop and the wake keys go before
        // any directory is emptied, so a page that lands meanwhile finds no key to match and
        // nothing writes them back; the Tor holds go with the controller's wipe below
        await stopWakeStateForWipe()
        // The whistle links end first, and the Tor state goes with them: nothing of a whistle may
        // run, or stay on disk, once what holds the account is erased
        await accountLinks.onSessionClosed()
        await torController.wipe()
        await noteReminderScheduler.cancelAll()
        await closeSessionStores()
        if isSessionOpened { await session().forgetErasedAccount() }
      },
      directories: { [unowned self] in wipedDirectories },
      leftovers: { [unowned self] in wipedLeftovers },
      installReset: installReset,
      eraseKeys: {
        wakeStore.clear()
        try platform.erasePushKeysAndState()
      },
      resetState: { [unowned self] in
        // The next account starts with auto-delete off and no backup reminder counting, as
        // Android's wipe deletes the preferences file; with the period off, refresh() takes the
        // pending task back, and the plan it asks for finds no count and takes the reminder
        // back.
        storage.clear()
        storageWork.refresh()
        wakeRefresh.cancel()
        diagLog.forget()
        // The session's graph lives on after the erase, with what it keeps in memory alone
        if isSessionOpened {
          session().ratchetService.forgetHolds()
          session().staleListRelay.forgetReleased()
          session().syncApplier.forgetTold()
        }
        // The attempts of the erased account stay in memory otherwise, a lockout with them, and
        // the next account's first PIN would be counted on top
        try? preferences.reloadPinAttemptInfo()
        // What the erased account accepted is announced to the next one, as a new install does.
        // The Keychain item is gone by now, and nothing waits for the check
        security.forgetAccepted()
        self.recheckIntegrity()
      },
      // The flag, the route and the palette stay through a failed erase: the screen that offers the
      // retry reads the flag, and the Keychain still holds the choice of Tor and of the palette. The
      // next account has chosen no level, reads as Maximum, is in Dark as the first launch, and has never been
      // accepted over the onion route
      onErased: { [unowned self] in
        // The next account starts with the presence check off
        _ = presenceState.delete()
        superseded.reset()
        route.reset()
        themeMode.reset()
        doubleTap.reset()
        messageTextSize.reset()
        screenSecurity.reset()
        // The account delete stops every advertise and the old phone's transfer holds the socket
        // down, both for the rest of the erased account. Android's restart drops them with the
        // process; this one lives on, and the next account must advertise its DIDs and connect
        if singles.isBuilt("mediatorAuthAdvertiser") { mediatorAuthAdvertiser.setStopped(false) }
        if singles.isBuilt("webSocketManager") { webSocketManager.setHeldDown(false) }
      })
  }

  /// Closes the database and Navia of the session, as Android's wipe closes its stores before it
  /// deletes their files. A store that was never opened is not made to be closed: the session's
  /// graph is only built when something built it, and Navia's close is a no-op until it is open.
  func closeSessionStores() async {
    if isSessionOpened { await session().database.closeForLock() }
    await naviaManager.close()
  }

  /// Signs the closings of this device's DIDs, and reads the one a refused AUTH is answered with.
  var closer: NaviaCloser {
    single { NaviaCloser(navia: naviaManager) }
  }

  /// Wipes this linked device when the mediator refuses the AUTH of one of its DIDs with the DID's
  /// closing. Both kinds of link and the main socket hand it the refusal.
  var leaveWhenClosed: LeaveWhenClosed {
    single {
      LeaveWhenClosed(
        closer: closer,
        erase: { [unowned self] in try await retireDevice()(notice: false) })
    }
  }

  /// Erases this phone and takes the app to Welcome: the old phone of a transfer, and a phone
  /// whose account moved to another one.
  public func retireDevice() -> RetireDeviceUseCase {
    RetireDeviceUseCase(
      teardown: authenticationStateManager,
      disconnectWebSocket: DisconnectWebSocketUseCase(
        webSocketRepository: webSocketRepository, receipts: deliveredReceipts),
      wipe: deviceWipe, erasedNotice: erasedNoticeStore,
      routing: WelcomeRouting(navigationHandler: navigationHandler))
  }
}

/// `ErasedPhoneRouting` through the app's navigation: the whole back stack goes, and Welcome is
/// what is left, as the restart after Android's erase lands on it.
struct WelcomeRouting: ErasedPhoneRouting {
  let navigationHandler: NavigationHandlerImpl

  func routeToWelcome() {
    navigationHandler.navigateAndClearStack(Destinations.welcome)
  }
}

/// `DeviceTraces` on the system: the registration for pushes, the notifications shown and waiting,
/// the badge, and the background tasks that were asked for. The pushes stop first, so none shows a
/// notification after the shown ones went. Nothing here throws or logs.
struct SystemDeviceTraces: DeviceTraces {
  let stopPushes: @MainActor @Sendable () -> Void

  func clear() async {
    await stopPushes()
    let center = UNUserNotificationCenter.current()
    center.removeAllDeliveredNotifications()
    center.removeAllPendingNotificationRequests()
    center.setBadgeCount(0) { _ in }
    BGTaskScheduler.shared.cancelAllTaskRequests()
  }
}
