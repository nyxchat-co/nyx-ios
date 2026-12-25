import FeatureLock
import Foundation
import NyxAttachments
import NyxData
import NyxDomain
import NyxL10n
import NyxNetwork
import NyxOnion
import NyxPay
import NyxPush
import NyxPushCore
import NyxSecurity
import NyxShareCore
import UIKit
import UserNotifications

/// What the app container is built over that the platform gives the app: the build's settings,
/// the app's directories and Keychain groups, and the system's notification center, lifecycles
/// and remote notification registration. `live()` is the app's; a test hands in its own.
public struct AppPlatform: Sendable {
  /// The team prefix the build put before the app's identifiers (`AppIdentifierPrefix`, ending
  /// in a dot), or empty for a build that has none.
  public var appIdentifierPrefix: String
  /// The app's private Keychain access group, the first of its entitlements.
  public var keychainAccessGroup: String
  /// The mediator the build names, or nil for a build without one.
  public var endpoint: MediatorEndpoint?
  /// The mediator's onion addresses the build names, or none: the only hosts Tor dials.
  public var onionHosts: OnionHosts
  /// The payment issuer's https origin the build names, or nil.
  public var payIssuerURL: String?
  /// Whether the build lets a person type an activation code.
  public var payCodeEntry: Bool
  /// The app's own `Library/Application Support`.
  public var applicationSupportDirectory: URL
  /// Where the share extension stages what another app shares into Nyx, in the app group; nil
  /// for a process with no app group container.
  public var shareInbox: ShareInbox?
  /// The push state the app shares with the notification service extension.
  public var pushStateStore: PushStateStore
  /// The device push keys' Keychain store, in the group the extension shares.
  public var pushKeyStore: any PushKeyStore
  /// The system's notification center.
  public var notificationCenter: any UserNotificationCenter
  /// The settings of Storage and of the backup reminder, in the plain preferences file the
  /// background work reads before there is a session.
  public var storageSettings: StoragePreferences
  /// The process's moves between the foreground and the background, which the app lock and the
  /// notifications' alerts follow: `ApplicationProcessLifecycle` in the app.
  public var processLifecycle: any ProcessLifecycle
  /// The same moves as the socket's liveness monitor follows them, each spell in the background
  /// in background task time, whose end it hears too: `ApplicationLifecycleSource` in the app.
  public var livenessLifecycle: any AppLifecycleSource
  /// Where the app lock keeps the time of the last trip to the background across processes.
  public var appLockBackgroundStore: any AppLockBackgroundStore
  /// Whether the device is unlocked, for the start check, the app lock and the calls' generic ring.
  public var protectedData: any ProtectedDataSource
  /// Whether the app is in the foreground, and each return to it: one for the process.
  public var visibility: any AppVisibility
  /// The long side of the device's screen in pixels: the size an attachment image is decoded to
  /// when its request names none, Android's display metrics.
  public var displayLongSide: Int
  /// The remote notification registration of `UIApplication`.
  public var remoteNotificationRegistration:
    @MainActor @Sendable () -> any RemoteNotificationRegistration

  public init(
    appIdentifierPrefix: String,
    keychainAccessGroup: String,
    endpoint: MediatorEndpoint?,
    onionHosts: OnionHosts,
    payIssuerURL: String? = nil,
    payCodeEntry: Bool = false,
    applicationSupportDirectory: URL,
    shareInbox: ShareInbox?,
    pushStateStore: PushStateStore,
    pushKeyStore: any PushKeyStore,
    notificationCenter: any UserNotificationCenter,
    storageSettings: StoragePreferences,
    processLifecycle: any ProcessLifecycle,
    livenessLifecycle: any AppLifecycleSource,
    appLockBackgroundStore: any AppLockBackgroundStore,
    protectedData: any ProtectedDataSource,
    visibility: any AppVisibility,
    displayLongSide: Int,
    remoteNotificationRegistration:
      @escaping @MainActor @Sendable () -> any RemoteNotificationRegistration
  ) {
    self.appIdentifierPrefix = appIdentifierPrefix
    self.keychainAccessGroup = keychainAccessGroup
    self.endpoint = endpoint
    self.onionHosts = onionHosts
    self.payIssuerURL = payIssuerURL
    self.payCodeEntry = payCodeEntry
    self.applicationSupportDirectory = applicationSupportDirectory
    self.shareInbox = shareInbox
    self.pushStateStore = pushStateStore
    self.pushKeyStore = pushKeyStore
    self.notificationCenter = notificationCenter
    self.storageSettings = storageSettings
    self.processLifecycle = processLifecycle
    self.livenessLifecycle = livenessLifecycle
    self.appLockBackgroundStore = appLockBackgroundStore
    self.protectedData = protectedData
    self.visibility = visibility
    self.displayLongSide = displayLongSide
    self.remoteNotificationRegistration = remoteNotificationRegistration
  }

  /// Deletes both device push keys and the push state: the leftovers of an earlier install, which
  /// the install reset erases with the Keychain services, and what the device wipe erases at the
  /// end. Every deletion is tried; the first failure is thrown after the last.
  ///
  /// - Throws: the first error a deletion threw.
  public func erasePushKeysAndState() throws {
    var first: (any Error)?
    for slot in DevicePushKeySlot.allCases {
      do { try pushKeyStore.deleteKey(at: slot) } catch { first = first ?? error }
    }
    do { try pushStateStore.clear() } catch { first = first ?? error }
    if let first { throw first }
  }

  /// The app lock's view of `processLifecycle`.
  var appLockLifecycle: any AppLockLifecycleSource {
    ProcessAppLockLifecycle(lifecycle: processLifecycle)
  }

  /// The `Info.plist` key of the team prefix, written as `$(AppIdentifierPrefix)` and expanded by
  /// the build.
  static let appIdentifierPrefixKey = "NyxAppIdentifierPrefix"

  /// The app's platform: the settings of the main bundle's `Info.plist`, the app's containers,
  /// `UNUserNotificationCenter` and `UIApplication`.
  @MainActor
  public static func live(bundle: Bundle = .main) -> AppPlatform {
    let prefix = appIdentifierPrefix(in: bundle)
    let applicationSupport = URL.applicationSupportDirectory
    return AppPlatform(
      appIdentifierPrefix: prefix,
      keychainAccessGroup: KeychainAccessGroup.appPrivate(identifierPrefix: prefix),
      endpoint: MediatorEndpoint.fromBundle(bundle),
      onionHosts: OnionHosts.from(info: bundle.infoDictionary),
      payIssuerURL: PayIssuerOrigin.from(info: bundle.infoDictionary),
      payCodeEntry: PayIssuerOrigin.codeEntry(info: bundle.infoDictionary),
      applicationSupportDirectory: applicationSupport,
      shareInbox: ShareInbox.appGroup(),
      pushStateStore: PushStateStore.appGroup()
        ?? PushStateStore(baseDirectory: applicationSupport),
      pushKeyStore: PushKeyKeychain(bundle: bundle)
        ?? PushKeyKeychain(accessGroup: prefix + PushKeyKeychain.sharedGroupSuffix),
      notificationCenter: SystemUserNotificationCenter(center: .current()),
      storageSettings: StoragePreferences(),
      processLifecycle: ApplicationProcessLifecycle(),
      livenessLifecycle: ApplicationLifecycleSource(),
      appLockBackgroundStore: FileAppLockBackgroundStore(directory: applicationSupport),
      protectedData: UIKitProtectedData(),
      visibility: AppForegroundStarts(),
      displayLongSide: Int(
        max(UIScreen.main.nativeBounds.width, UIScreen.main.nativeBounds.height)),
      remoteNotificationRegistration: { UIApplication.shared }
    )
  }

  /// The team prefix `bundle`'s `Info.plist` names, or empty when it names none or the build left
  /// it unexpanded.
  static func appIdentifierPrefix(in bundle: Bundle) -> String {
    guard let prefix = bundle.object(forInfoDictionaryKey: appIdentifierPrefixKey) as? String,
      !prefix.contains("$(")
    else { return "" }
    return prefix
  }
}
