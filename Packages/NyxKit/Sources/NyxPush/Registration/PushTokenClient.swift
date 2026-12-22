import Foundation
import NyxFoundation
import NyxNetwork
import UIKit
import os

/// This install's APNs device token: the port of nyx-android's `PushTokenClient`, the token half of
/// it. `APNsTokenClient` is the one implementation, and the one type in the app that registers for
/// remote notifications.
///
/// Every call may contact Apple, so callers check the privacy level's push first, and `PushTokens` is the one caller. iOS has no Firebase Installation, so there is
/// no `deleteInstallation()`.
public protocol PushTokenClient: Sendable {
  /// Unregisters this install from APNs (`unregisterForRemoteNotifications`), so the token it
  /// had stops waking it.
  func deleteToken() async throws

  /// The current device token, as lowercase hex: registers for remote notifications and waits for
  /// the token APNs hands the app, for at most `APNsTokenClient.tokenWait`.
  ///
  /// - Throws: `APNsTokenError` when the registration failed or was not answered in time;
  ///   `CancellationError` when the calling task is cancelled first.
  func fetchToken() async throws -> String

  /// Whether this install may hold a token at APNs: it is registered for remote notifications.
  /// `PushTokens` asks it besides `PushState.apnsContacted`, Android's `firebaseContacted`, which
  /// also covers a registration the system has not answered yet.
  func isRegistered() async -> Bool
}

/// Why `APNsTokenClient` has no token. Its text names the case only.
public enum APNsTokenError: Error, Sendable, Hashable, CustomStringConvertible {
  /// The system could not register for remote notifications
  /// (`didFailToRegisterForRemoteNotificationsWithError`), as without the `aps-environment`
  /// entitlement or a connection to APNs.
  case registrationFailed

  /// APNs handed the app neither a token nor a failure within `APNsTokenClient.tokenWait`. The
  /// system can leave a registration unanswered for as long as APNs is out of reach, as while the
  /// network blocks Apple's push servers.
  case timedOut

  public var description: String {
    switch self {
    case .registrationFailed: "APNs registration failed"
    case .timedOut: "APNs registration not answered in time"
    }
  }
}

/// What `APNsTokenClient` needs of `UIApplication`: the three calls of remote notification
/// registration, which run on the main actor. A seam, so the client is tested without the
/// application object.
@MainActor
public protocol RemoteNotificationRegistration: Sendable {
  func registerForRemoteNotifications()
  func unregisterForRemoteNotifications()
  var isRegisteredForRemoteNotifications: Bool { get }
}

extension UIApplication: RemoteNotificationRegistration {}

/// `PushTokenClient` over `UIApplication`'s remote notification registration.
///
/// The token arrives in the app delegate, which hands it on: its
/// `application(_:didRegisterForRemoteNotificationsWithDeviceToken:)` calls
/// `didRegisterForRemoteNotifications(deviceToken:)`, and its
/// `application(_:didFailToRegisterForRemoteNotificationsWithError:)` calls
/// `didFailToRegisterForRemoteNotifications()`. A token goes to every `fetchToken()` waiting for
/// one; a token that arrives while none waits, as when APNs hands the app a new one, goes to
/// `onNewToken`, the iOS side of FCM's `onNewToken` (`PushWakeHandler.onNewToken(_:)`). A fetch
/// waits at most `tokenWait`, then throws `APNsTokenError.timedOut` and stops waiting, so a token
/// that comes later goes to `onNewToken` too.
///
/// Constructing it registers nothing. No token reaches a log line. Safe from any thread.
public final class APNsTokenClient: PushTokenClient {
  /// How long a fetch waits for APNs: as long as a control request waits for the mediator's
  /// answer. A fetch runs under `PushTokens`' lock, which the level's clean-up and the logout's
  /// token deletion wait for, so an unanswered registration holds them up no longer than this; it
  /// then fails as any failed attempt does, and the registration stays owed.
  static let tokenWait = AppConstants.Mediator.controlReplyTimeout

  private struct State: Sendable {
    var nextWaiter = 0
    var waiters: [Int: CheckedContinuation<String, any Error>] = [:]
  }

  private let registration: any RemoteNotificationRegistration
  private let onNewToken: @Sendable (String) -> Void
  private let log: NyxLog
  private let clock: any Clock<Duration>
  private let state = OSAllocatedUnfairLock(initialState: State())

  /// The client of `registration`, the app's `UIApplication`, handing a token nobody waits for to
  /// `onNewToken`.
  public convenience init(
    registration: any RemoteNotificationRegistration,
    onNewToken: @escaping @Sendable (String) -> Void
  ) {
    self.init(
      registration: registration, onNewToken: onNewToken, log: NyxLog(.push),
      clock: ContinuousClock())
  }

  /// The client of `registration`, logging to `log` and timing a fetch's wait on `clock`.
  init(
    registration: any RemoteNotificationRegistration,
    onNewToken: @escaping @Sendable (String) -> Void,
    log: NyxLog,
    clock: any Clock<Duration>
  ) {
    self.registration = registration
    self.onNewToken = onNewToken
    self.log = log
    self.clock = clock
  }

  public func deleteToken() async throws {
    await registration.unregisterForRemoteNotifications()
  }

  public func fetchToken() async throws -> String {
    let token = try await withTimeoutOrNil(Self.tokenWait, clock: clock) { [self] in
      try await waitForToken()
    }
    guard let token else {
      log.warning("APNs registration not answered in time")
      throw APNsTokenError.timedOut
    }
    return token
  }

  /// Registers for remote notifications and waits until APNs hands over a token or the system
  /// reports a failure. Cancelled, it stops waiting at once and throws `CancellationError`.
  private func waitForToken() async throws -> String {
    let id = state.withLock { state in
      defer { state.nextWaiter += 1 }
      return state.nextWaiter
    }
    let registration = registration
    return try await withTaskCancellationHandler {
      try await withCheckedThrowingContinuation {
        (continuation: CheckedContinuation<String, any Error>) in
        // Checked under the lock the cancellation handler takes, so a cancellation either finds
        // the waiter or is seen here.
        let cancelled = state.withLock { state in
          if Task.isCancelled { return true }
          state.waiters[id] = continuation
          return false
        }
        if cancelled {
          continuation.resume(throwing: CancellationError())
        } else {
          Task { @MainActor in registration.registerForRemoteNotifications() }
        }
      }
    } onCancel: {
      let waiter = state.withLock { $0.waiters.removeValue(forKey: id) }
      waiter?.resume(throwing: CancellationError())
    }
  }

  public func isRegistered() async -> Bool {
    await registration.isRegisteredForRemoteNotifications
  }

  /// APNs handed the app `deviceToken`: for every `fetchToken()` waiting, or else for
  /// `onNewToken`.
  public func didRegisterForRemoteNotifications(deviceToken: Data) {
    let token = Self.hex(deviceToken)
    let waiters = takeWaiters()
    guard !waiters.isEmpty else {
      onNewToken(token)
      return
    }
    for waiter in waiters { waiter.resume(returning: token) }
  }

  /// The system could not register for remote notifications: every `fetchToken()` waiting throws
  /// `APNsTokenError.registrationFailed`. The system's error is not logged, since it can name
  /// the app's identifiers.
  public func didFailToRegisterForRemoteNotifications() {
    let waiters = takeWaiters()
    log.warning("APNs registration failed")
    for waiter in waiters { waiter.resume(throwing: APNsTokenError.registrationFailed) }
  }

  /// How many `fetchToken()` calls wait for a token.
  var waiterCount: Int { state.withLock { $0.waiters.count } }

  /// `token` as APNs expects it in a provider's request: two lowercase hex digits per byte.
  static func hex(_ token: Data) -> String {
    let digits = Array("0123456789abcdef".utf8)
    var text: [UInt8] = []
    text.reserveCapacity(token.count * 2)
    for byte in token {
      text.append(digits[Int(byte >> 4)])
      text.append(digits[Int(byte & 0x0f)])
    }
    return String(decoding: text, as: UTF8.self)
  }

  private func takeWaiters() -> [CheckedContinuation<String, any Error>] {
    state.withLock { state in
      defer { state.waiters = [:] }
      return Array(state.waiters.values)
    }
  }
}
