import BackgroundTasks
import Foundation
import NyxAttachments
import NyxCall
import NyxData
import NyxDesignSystem
import NyxDomain
import NyxFoundation
import NyxPush
import NyxPushCore
import NyxSecurity
import NyxWake
import UIKit
import UserNotifications

/// The app's delegate: the process start, the background tasks, the APNs token and the taps on the
/// app's notifications. What nyx-android's `NyxChat`, `MainActivity` and `NyxMessagingService`
/// receive from the system.
///
/// The container and the shell are made the first time either is asked for, once the Keychain an
/// earlier install of the app left is emptied (`InstallReset`), so no store of a key reads
/// it. When the reset still throws after `resetAttempts` tries, nothing is made for the process:
/// no store of a key reads the earlier install's items, and nothing set up now is lost to the
/// reset the next launch runs again. `NyxApp` asks for the shell as it draws its scene, and shows
/// `AppStartFailedView` when there is none; `application(_:didFinishLaunchingWithOptions:)`
/// registers the background tasks, makes itself the notification centre's delegate and starts the
/// process (`AppContainer.startProcess()`).
///
/// In a debug build, a launch from the UI tests also does what `UITestLaunch` asks: it empties the
/// app's storage before anything is made, builds the container over the platform with no
/// mediator, and seeds the container before the process starts. Any other launch asks nothing of
/// it, and a release build has no hook to ask.
@MainActor
public final class NyxAppDelegate: NSObject, UIApplicationDelegate,
  UNUserNotificationCenterDelegate
{
  /// How many times the launch tries the Keychain reset before it makes nothing.
  static let resetAttempts = 3

  private let log = NyxLog(.app)

  /// The orientations the app rotates to: all but upside down, and portrait alone over a call.
  private static var orientations: UIInterfaceOrientationMask = .allButUpsideDown

  /// Holds the app in portrait while `locked`, turning the phone upright if it lies on its side.
  static func lockPortrait(_ locked: Bool) {
    orientations = locked ? .portrait : .allButUpsideDown
    let scene = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }.first
    scene?.keyWindow?.rootViewController?.setNeedsUpdateOfSupportedInterfaceOrientations()
    scene?.requestGeometryUpdate(.iOS(interfaceOrientations: orientations))
  }

  public func application(
    _ application: UIApplication, supportedInterfaceOrientationsFor window: UIWindow?
  ) -> UIInterfaceOrientationMask {
    Self.orientations
  }

  /// What the launch made, decided once for the process: nil when the Keychain reset threw.
  private lazy var made: (container: AppContainer, shell: AppShell)? = {
    #if DEBUG
      let launch = UITestLaunch.current
      launch?.emptyStorage()
      let platform = UITestLaunch.platform(AppPlatform.live(), for: launch)
    #else
      let platform = AppPlatform.live()
    #endif
    return Self.make(
      platform: platform,
      reset: InstallReset(
        accessGroup: platform.keychainAccessGroup,
        alsoErasing: { try platform.erasePushKeysAndState() }))
  }()

  /// The PushKit registry of a launch that has no container to ring through: it reports each VoIP
  /// push to CallKit and ends it at once.
  private var reportOnlyPushRegistry: VoipPushRegistry?

  override public init() {
    super.init()
  }

  /// A delegate over an object graph that is already made, for what the tests ask of it.
  init(made: (container: AppContainer, shell: AppShell)?) {
    super.init()
    self.made = made
  }

  /// The app's object graph, or nil when the Keychain an earlier install left could not be emptied.
  public var container: AppContainer? { made?.container }

  /// The app's screens, or nil when the Keychain an earlier install left could not be emptied.
  public var shell: AppShell? { made?.shell }

  /// The container and the shell over `platform`, made once `reset` returns: nil when each of
  /// `attempts` tries threw, and then nothing is made, no store of a key among it.
  static func make(
    platform: AppPlatform, reset: InstallReset, attempts: Int = resetAttempts
  ) -> (container: AppContainer, shell: AppShell)? {
    let log = NyxLog(.app)
    for attempt in 1...attempts {
      do {
        _ = try reset.resetIfNewInstall()
        let container = AppContainer(platform: platform)
        return (container, AppShell(container: container))
      } catch {
        log.error("Keychain not reset for a new install, try \(attempt): \(errorTypeName(error))")
      }
    }
    return nil
  }

  public func application(
    _ application: UIApplication,
    didFinishLaunchingWithOptions launchOptions: [UIApplication.LaunchOptionsKey: Any]? = nil
  ) -> Bool {
    let container = container
    registerBackgroundTasks(container)
    UNUserNotificationCenter.current().delegate = self
    #if DEBUG
      if let container { UITestLaunch.current?.prepare(container) }
    #endif
    guard let container else {
      reportOnlyPushRegistry = VoipPushRegistry.reportingOnly()
      return true
    }
    // PushKit kills a process that is woken by a VoIP push and does not report a call, so the
    // registry exists on every launch, before the presence check can hold the rest back.
    _ = container.voipPushRegistry
    // The presence check looks before anything is shown or started. A deadline that has passed
    // starts the erase and the rest of the start waits for it: nothing else runs a second wipe
    Self.start(after: container.presenceCheck) {
      container.startProcess()
      container.startCalls()
      container.scheduleWakeRefresh()
    }
    return true
  }

  /// Runs `start` once the presence check has looked: at once when nothing is due, and after the
  /// erase when the deadline has passed. `start` runs whatever the erase returned: an erase that
  /// could not finish keeps its state, the presence observers `start` brings up retry it at the
  /// next look, and an app that never started would never look again. The task of a start that
  /// waited is returned.
  @discardableResult
  static func start(
    after presence: PresenceCheck, _ start: @escaping @MainActor () -> Void
  ) -> Task<Void, Never>? {
    switch presence.check() {
    case .clear:
      start()
      return nil
    case .erase:
      return Task { @MainActor in
        _ = await presence.erase()
        start()
      }
    case .erasing:
      return Task { @MainActor in
        _ = await presence.awaitErase()
        start()
      }
    }
  }

  /// Whether the system may load an extension of `extensionPoint`. Only a keyboard is ever refused,
  /// and only while a composer that must not show its text to the keyboards of other apps is on
  /// screen (`ThirdPartyKeyboardPolicy`); with no container nothing is on screen.
  public func application(
    _ application: UIApplication,
    shouldAllowExtensionPointIdentifier extensionPointIdentifier: UIApplication
      .ExtensionPointIdentifier
  ) -> Bool {
    container?.thirdPartyKeyboardPolicy.allows(extensionPointIdentifier) ?? true
  }

  /// The tasks, each registered before the launch ends, as `BGTaskScheduler` asks: the transfers'
  /// queued work and retries run on the worker, the daily auto-delete on its own worker, and the
  /// user's uploads and downloads on the continued-processing service, by their own identifiers, from
  /// iOS 26. With no container, each task the system launches ends at once, failed.
  ///
  /// The system calls each launch handler on a queue of its own (`using: nil`), so none is a
  /// closure made here: one made in a method of this class would be isolated to the main actor,
  /// which Swift 6 checks as the handler starts, and the process would trap. Each comes from
  /// `launchHandler(_:otherwise:)` or is `failLaunchedTask(_:)`, neither of them isolated.
  private func registerBackgroundTasks(_ container: AppContainer?) {
    let scheduler = BGTaskScheduler.shared
    let worker = container?.transferWorker
    for identifier in [
      PlatformTransferScheduler.queuedTaskIdentifier,
      PlatformTransferScheduler.uploadRetryTaskIdentifier,
      PlatformTransferScheduler.downloadRetryTaskIdentifier,
    ] {
      let handler: @Sendable (BGTask) -> Void =
        worker.map { Self.launchHandler($0.handle, otherwise: Self.failLaunchedTask) }
        ?? Self.failLaunchedTask
      let registered = RegisteredTransferTasks.register(identifier, launchHandler: handler)
      if !registered { log.error("Background task not registered: \(identifier)") }
    }
    let autoDelete = container?.autoDeleteWorker
    let autoDeleteHandler: @Sendable (BGTask) -> Void =
      autoDelete.map { Self.launchHandler($0.handle, otherwise: Self.failLaunchedTask) }
      ?? Self.failLaunchedTask
    let autoDeleteIdentifier = BackgroundStorageWorkScheduler.autoDeleteTaskIdentifier
    let autoDeleteRegistered = scheduler.register(
      forTaskWithIdentifier: autoDeleteIdentifier, using: nil, launchHandler: autoDeleteHandler)
    if !autoDeleteRegistered {
      log.error("Background task not registered: \(autoDeleteIdentifier)")
    }
    let presenceWorker = container?.presenceWorker
    let presenceHandler: @Sendable (BGTask) -> Void =
      presenceWorker.map { Self.launchHandler($0.handle, otherwise: Self.failLaunchedTask) }
      ?? Self.failLaunchedTask
    // No log line for this task: it must leave no sign of what it is for
    _ = scheduler.register(
      forTaskWithIdentifier: SystemPresenceScheduler.wakeTaskIdentifier, using: nil,
      launchHandler: presenceHandler)
    let wakeWorker = container?.wakeRefreshWorker
    let wakeHandler: @Sendable (BGTask) -> Void =
      wakeWorker.map { Self.launchHandler($0.handle, otherwise: Self.failLaunchedTask) }
      ?? Self.failLaunchedTask
    // No log line for this task either: it must leave no sign of what it is for
    _ = scheduler.register(
      forTaskWithIdentifier: WakeRefreshScheduler.taskIdentifier, using: nil,
      launchHandler: wakeHandler)
    if #available(iOS 26, *) {
      let service = container?.userTransferJobService
      for identifier in [
        PlatformTransferScheduler.uploadTaskIdentifier,
        PlatformTransferScheduler.downloadTaskIdentifier,
      ] {
        let handler: @Sendable (BGTask) -> Void =
          service.map { Self.launchHandler($0.handle, otherwise: Self.failLaunchedTask) }
          ?? Self.failLaunchedTask
        let registered = RegisteredTransferTasks.register(identifier, launchHandler: handler)
        if !registered { log.error("Background task not registered: \(identifier)") }
      }
    }
  }

  /// The launch handler that hands a task of the kind `handle` takes to it, and any other task to
  /// `fail`. Made outside the main actor, so it runs on whatever queue the system calls it on.
  nonisolated static func launchHandler<Launched, Handled>(
    _ handle: @escaping @Sendable (Handled) -> Void,
    otherwise fail: @escaping @Sendable (Launched) -> Void
  ) -> @Sendable (Launched) -> Void {
    { task in
      guard let handled = task as? Handled else {
        fail(task)
        return
      }
      handle(handled)
    }
  }

  /// Ends `task` at once, failed: a task of a kind its handler does not run, or one launched in a
  /// process that made no container.
  nonisolated static func failLaunchedTask(_ task: BGTask) {
    task.setTaskCompleted(success: false)
  }

  // MARK: - The APNs token

  public func application(
    _ application: UIApplication,
    didRegisterForRemoteNotificationsWithDeviceToken deviceToken: Data
  ) {
    container?.apnsTokenClient.didRegisterForRemoteNotifications(deviceToken: deviceToken)
  }

  public func application(
    _ application: UIApplication,
    didFailToRegisterForRemoteNotificationsWithError error: any Error
  ) {
    log.warning("Remote notifications not registered: \(errorTypeName(error))")
    container?.apnsTokenClient.didFailToRegisterForRemoteNotifications()
  }

  // MARK: - The notifications

  /// A tap on one of the app's notifications, or on a wake's alert: the list it announced
  /// (`NotificationRouteHandler`), or for the backup reminder, Create backup
  /// (`AppShell.handleBackupReminderTap()`), which its category tells from the rest.
  ///
  /// The completion handler takes the app's snapshot, which UIKit allows on the main thread only;
  /// the `async` form of this method calls it from a background thread and the app aborts.
  public nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    didReceive response: UNNotificationResponse,
    withCompletionHandler completionHandler: @escaping () -> Void
  ) {
    let isTap = response.actionIdentifier == UNNotificationDefaultActionIdentifier
    let content = response.notification.request.content
    let category = content.categoryIdentifier
    let userInfo = UserInfo(content.userInfo)
    let completion = MainCompletion(call: completionHandler)
    Task { @MainActor in
      if isTap {
        _ = self.shell?.handleNotificationTap(
          categoryIdentifier: category, userInfo: userInfo.value)
      }
      completion.call()
    }
  }

  /// A notification that arrives while the app is in the foreground. A wake's alert goes to
  /// Notification Centre without a banner or a sound, as Android posts a wake passively in the
  /// foreground (`SystemIncomingNotifier.notifyWake`), and so does a notification the app posted
  /// passively; one that alerts shows as it would in the background.
  public nonisolated func userNotificationCenter(
    _ center: UNUserNotificationCenter,
    willPresent notification: UNNotification,
    withCompletionHandler completionHandler:
      @escaping (UNNotificationPresentationOptions) -> Void
  ) {
    let content = notification.request.content
    let isWake = content.userInfo[WakeContent.kindsKey] != nil
    completionHandler(
      isWake || content.interruptionLevel == .passive ? [.list] : [.banner, .list, .sound])
  }
}

/// The system's completion handler carried onto the main actor, where alone it is called.
private struct MainCompletion: @unchecked Sendable {
  let call: () -> Void
}

/// A notification's `userInfo` carried onto the main actor: a property list of strings and arrays
/// of strings, which nothing mutates.
private struct UserInfo: @unchecked Sendable {
  let value: [AnyHashable: Any]

  init(_ value: [AnyHashable: Any]) {
    self.value = value
  }
}
