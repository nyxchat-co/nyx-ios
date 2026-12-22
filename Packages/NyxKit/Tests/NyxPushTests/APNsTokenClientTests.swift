import Foundation
import NyxTestSupport
import Testing
import os

@testable import NyxPush

/// `UIApplication`'s remote notification registration as the client sees it: it records each call
/// and says the install is registered once it asked to be, until it asked not to be. With
/// `registers` false, a request to register is still pending with the system, which says the
/// install is not registered yet.
@MainActor
final class FakeRemoteNotificationRegistration: RemoteNotificationRegistration {
  private(set) var registerCalls = 0
  private(set) var unregisterCalls = 0
  var isRegisteredForRemoteNotifications = false
  var registers = true

  func registerForRemoteNotifications() {
    registerCalls += 1
    if registers { isRegisteredForRemoteNotifications = true }
  }

  func unregisterForRemoteNotifications() {
    unregisterCalls += 1
    isRegisteredForRemoteNotifications = false
  }
}

/// Pins `APNsTokenClient`, the iOS side of nyx-android's `FirebasePushTokenClient`, which Android
/// tests only through the push registrar's fake: a fetch registers with APNs and waits for the
/// token the app delegate hands on, as lowercase hex; a token nobody waits for goes to the new
/// token handler; a failed registration fails every waiting fetch; a fetch APNs does not answer
/// within its wait fails; a cancelled fetch stops waiting; and no token reaches a log line.
@MainActor
@Suite(.timeLimit(.minutes(1)))
final class APNsTokenClientTests {
  static let deviceToken = Data([0x00, 0x0f, 0xab, 0xff, 0x10, 0x7e])
  static let hex = "000fabff107e"

  private let registration = FakeRemoteNotificationRegistration()
  private let newTokens = OSAllocatedUnfairLock(initialState: [String]())
  private let sink = RecordingLogSink()
  private let clock = TestClock()
  private let client: APNsTokenClient

  init() {
    let newTokens = newTokens
    client = APNsTokenClient(
      registration: registration, onNewToken: { token in newTokens.withLock { $0.append(token) } },
      log: sink.log(.push), clock: clock)
  }

  @Test("should register nothing until a fetch asks")
  func nothingAtConstruction() {
    #expect(registration.registerCalls == 0)
    #expect(client.waiterCount == 0)
  }

  @Test("should register for remote notifications and hand back the token as lowercase hex")
  func fetch() async throws {
    // Given
    let client = client
    let fetch = Task { try await client.fetchToken() }
    #expect(await waitUntil { client.waiterCount == 1 && registration.registerCalls == 1 })

    // When - the app delegate hands the token on
    client.didRegisterForRemoteNotifications(deviceToken: Self.deviceToken)

    // Then
    #expect(try await fetch.value == Self.hex)
    #expect(newTokens.withLock { $0 }.isEmpty)
    #expect(await client.isRegistered())
  }

  @Test("should hand the token to every fetch waiting for one")
  func everyWaiter() async throws {
    // Given
    let client = client
    let first = Task { try await client.fetchToken() }
    let second = Task { try await client.fetchToken() }
    #expect(await waitUntil { client.waiterCount == 2 })

    // When
    client.didRegisterForRemoteNotifications(deviceToken: Self.deviceToken)

    // Then
    #expect(try await first.value == Self.hex)
    #expect(try await second.value == Self.hex)
    #expect(client.waiterCount == 0)
  }

  @Test("should hand a token nobody waits for to the new token handler")
  func newToken() {
    // When - APNs hands the app a new token on its own
    client.didRegisterForRemoteNotifications(deviceToken: Self.deviceToken)

    // Then
    #expect(newTokens.withLock { $0 } == [Self.hex])
  }

  @Test("should fail every waiting fetch when the registration fails, logging no detail")
  func registrationFailed() async throws {
    // Given
    let client = client
    let fetch = Task { try await client.fetchToken() }
    #expect(await waitUntil { client.waiterCount == 1 })

    // When
    client.didFailToRegisterForRemoteNotifications()

    // Then
    await #expect(throws: APNsTokenError.registrationFailed) { try await fetch.value }
    #expect(sink.messages(at: .warning) == ["APNs registration failed"])
    #expect(client.waiterCount == 0)
  }

  @Test(
    "should fail a fetch APNs does not answer within the wait, and hand a later token to the new token handler"
  )
  func timedOut() async throws {
    // Given
    let client = client
    let fetch = Task { try await client.fetchToken() }
    #expect(await waitUntil { client.waiterCount == 1 && clock.sleeperCount == 1 })

    // When - APNs answers neither way, as while the network blocks Apple's push servers
    clock.advance(by: APNsTokenClient.tokenWait)

    // Then
    await #expect(throws: APNsTokenError.timedOut) { try await fetch.value }
    #expect(client.waiterCount == 0)
    #expect(sink.messages(at: .warning) == ["APNs registration not answered in time"])
    client.didRegisterForRemoteNotifications(deviceToken: Self.deviceToken)
    #expect(newTokens.withLock { $0 } == [Self.hex])
  }

  @Test("should wait 10 s for the token, and stop the wait once it comes")
  func answeredWithinTheWait() async throws {
    // Given
    let client = client
    let fetch = Task { try await client.fetchToken() }
    #expect(await waitUntil { client.waiterCount == 1 && clock.sleeperCount == 1 })

    // When - the token comes just before the wait is over
    clock.advance(by: .seconds(10) - .milliseconds(1))
    #expect(client.waiterCount == 1)
    client.didRegisterForRemoteNotifications(deviceToken: Self.deviceToken)

    // Then
    #expect(try await fetch.value == Self.hex)
    #expect(clock.sleeperCount == 0)
    #expect(APNsTokenClient.tokenWait == .seconds(10))
  }

  @Test("should stop a cancelled fetch waiting, and hand a later token to the new token handler")
  func cancelledWhileWaiting() async throws {
    // Given
    let client = client
    let fetch = Task { try await client.fetchToken() }
    #expect(await waitUntil { client.waiterCount == 1 })

    // When
    fetch.cancel()

    // Then
    await #expect(throws: CancellationError.self) { try await fetch.value }
    #expect(client.waiterCount == 0)
    client.didRegisterForRemoteNotifications(deviceToken: Self.deviceToken)
    #expect(newTokens.withLock { $0 } == [Self.hex])
  }

  @Test("should register nothing for a fetch cancelled before it started waiting")
  func cancelledBeforeWaiting() async throws {
    // Given
    let client = client
    let fetch = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return try await client.fetchToken()
    }

    // Then
    await #expect(throws: CancellationError.self) { try await fetch.value }
    #expect(client.waiterCount == 0)
    #expect(registration.registerCalls == 0)
  }

  @Test("should unregister the install when the token is deleted")
  func deleteToken() async throws {
    // Given
    registration.registerForRemoteNotifications()

    // When
    try await client.deleteToken()

    // Then
    #expect(registration.unregisterCalls == 1)
    #expect(!(await client.isRegistered()))
  }

  @Test("should log no token")
  func noTokenLogged() async throws {
    // When
    let client = client
    let fetch = Task { try await client.fetchToken() }
    #expect(await waitUntil { client.waiterCount == 1 })
    client.didRegisterForRemoteNotifications(deviceToken: Self.deviceToken)
    _ = try await fetch.value
    client.didRegisterForRemoteNotifications(deviceToken: Self.deviceToken)
    client.didFailToRegisterForRemoteNotifications()

    // Then
    #expect(!sink.messages.joined(separator: "\n").contains(Self.hex))
  }

  @Test("should write two lowercase hex digits per byte")
  func hexDigits() {
    #expect(APNsTokenClient.hex(Data()) == "")
    #expect(APNsTokenClient.hex(Data((0...255).map(UInt8.init))).count == 512)
    #expect(APNsTokenClient.hex(Data([0x00, 0x09, 0x0a, 0xf0, 0xff])) == "00090af0ff")
  }
}
