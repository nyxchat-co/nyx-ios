import Foundation
import NyxDomain
import NyxFoundation
import NyxProtocol
import NyxPushCore
import NyxTestSupport
import Testing
import os

@testable import NyxPush

/// Pins the registrar of `docs/protocols/push.md`, "Registration" against a fake control client,
/// one `ControlResult` at a time: the port of nyx-android's `PushRegistrarTest`.
/// - automatic at Standard and Medium from the PIN: the first connection whose session lists `push/1` registers, and a
///   connection without it sends nothing and contacts no APNs;
/// - `push-register` carries `apns`, the token, a fresh device push key and `wakes`, which is
///   `["message"]` while message notifications can show and never holds `ring`; each attempt gets a
///   fresh id and a fresh key in the slot that is not current;
/// - an ACK makes the key current, deletes the previous one, and records the day and the `wakes`;
/// - `forbidden` and `invalid` replace the token and register the new one; `rate_limited` and
///   `unavailable` with `retry_after_s` leave the registration for a later connection;
///   `unavailable` without `retry_after_s` was overtaken by a later push frame of the account, so
///   the frame is not sent again and its key does not become current; no answer, a lost connection
///   and a frame that was never written leave it for a later connection too;
/// - the 7-day refresh, the change of `wakes`, and `push-unregister "apns"` when they become empty;
/// - one push frame at a time, each built from the intent at send time, pending-register and
///   pending-unregister never both set;
/// - a change of the privacy level and the logout, with their APNs clean-up, and a token deletion the logout
///   could not make, made first at the next sync.
///
/// The cases under "iOS" also pin what APNs does differently: it hands an install the same token
/// again after a replacement more often than not, which leaves the registration owed with no
/// second frame and no second replacement until a logout, and a fetch it does not answer, which
/// holds up neither a change of level nor the logout. `RecordingTokenClient` keeps the install's token
/// across a deletion, as APNs does; the cases ported from Android that need FCM's new token set
/// `rotates`.
///
/// Android's `should send nothing and contact no Firebase server when Google Play services is
/// missing` has no iOS counterpart: APNs needs no Play services. iOS has no Firebase
/// Installation, so every clean-up Android expects as `delete`, `deleteInstallation` is `delete`
/// here, and Android's `firebaseContacted` is `PushState.apnsContacted`, which iOS also reads
/// together with what the system says of the registration (`RecordingTokenClient.registered`).
@Suite(.timeLimit(.minutes(1)))
final class PushRegistrarTests {
  static let pushRegister = "https://didcomm.org/navia/1.0/push-register"
  static let pushUnregister = "https://didcomm.org/navia/1.0/push-unregister"

  /// An epoch day: 2025-10-05.
  static let day: Int64 = 20_366

  private let folder = TemporaryFolder()
  let keystore = InMemoryPushKeyStore()
  let store: PushStateStore
  let keys: DevicePushKeys
  let tokenClient = RecordingTokenClient()
  let tokens: PushTokens
  let control = FakePushControl()
  private let notifier = FakeWakeNotifier()
  let resumedSignal = PushResumedSignal()
  let sink = RecordingLogSink()
  let clock = TestClock()
  private let todayState = OSAllocatedUnfairLock(initialState: PushRegistrarTests.day)
  private let pushAllowed = OSAllocatedUnfairLock<Bool?>(initialState: true)
  /// Whether the level is positively Standard, as the route store says it.
  let direct = OSAllocatedUnfairLock(initialState: false)

  init() {
    store = PushStateStore(baseDirectory: folder.url.appending(path: "group"))
    keys = DevicePushKeys(store: keystore)
    tokens = PushTokens(client: tokenClient, store: store)
  }

  var today: Int64 {
    get { todayState.withLock { $0 } }
    set { todayState.withLock { $0 = newValue } }
  }

  /// The registrar under test, over `tokens` when given.
  func registrar(
    tokens: PushTokens? = nil, withdrawn: @escaping @Sendable () async -> Void = {}
  ) -> PushRegistrar {
    let todayState = todayState
    let pushAllowed = pushAllowed
    let direct = direct
    return PushRegistrar(
      control: control, store: store, keys: keys, tokens: tokens ?? self.tokens,
      wakeNotifier: notifier, resumedSignal: resumedSignal,
      today: { todayState.withLock { $0 } }, newID: WireLimits.newID, clock: clock,
      log: sink.log(.push), pushAllowed: { pushAllowed.withLock { $0 } },
      dismissAllowed: { direct.withLock { $0 } }, withdrawn: withdrawn)
  }

  /// Sets whether the privacy level lets the push service wake the phone.
  func allowPush(_ allowed: Bool?) { pushAllowed.withLock { $0 = allowed } }

  /// Moves the privacy level to one that does or does not allow push, as the level's use case does.
  func moveLevel(_ registrar: PushRegistrar, pushAllowed allowed: Bool) async throws {
    allowPush(allowed)
    try await registrar.pushAllowanceChanged(to: allowed)
  }

  /// A registration made earlier: the token, the key in `slot`, the day and `["message"]`, with
  /// the install registered with APNs.
  func registered(_ slot: DevicePushKeySlot = .a, day: Int64 = PushRegistrarTests.day)
    throws
  {
    keystore.importRaw([UInt8](repeating: 9, count: 32), at: slot)
    try markInstallTokenReplaced()
    try store.update { state in
      var next = state
      next.token = "token-0"
      next.apnsContacted = true
      next.currentKey = slot
      next.registeredDay = day
      next.registeredWakes = [.message]
      return next
    }
    tokenClient.registered = true
  }

  /// The install marker the install's first registration leaves, written as `PushTokens` writes
  /// it.
  func markInstallTokenReplaced() throws {
    try store.makeDirectory()
    try Data().write(to: store.directory.appending(path: "install_marker"))
  }

  private func sentKey(_ frame: SentFrame) -> [UInt8]? {
    Base64Url.decode(frame.member("push_key")).map { Array($0) }
  }

  // MARK: - The gate

  @Test("should refresh a registration on a socket that stays up well inside the 30 day purge")
  func refreshFallsInsideThePurge() {
    let worst =
      PushRegistrar.refreshDays * 86_400
      + 2
      * (AppConstants.Mediator.readvertiseInterval + AppConstants.Mediator.readvertiseJitter)
      .components.seconds
    #expect(worst < (30 - 7) * 86_400)
  }

  @Test("should send nothing and contact no APNs on a connection without push-1")
  func nothingWithoutPush() async throws {
    // Given - an old mediator, or today's production
    control.listsPushFeature = false

    // When
    try await registrar().syncOnConnection()

    // Then
    #expect(control.sent.isEmpty)
    #expect(tokenClient.calls.isEmpty)
  }

  @Test("should register nothing while the mediator lists no apns-1, and once it does")
  func registersOnceApnsIsListed() async throws {
    // Given - a mediator with push/1 and no APNs configured
    control.listsApnsFeature = false
    let registrar = registrar()

    // When
    try await registrar.syncOnConnection()

    // Then - no token fetched, no frame sent
    #expect(control.sent.isEmpty)
    #expect(tokenClient.calls.isEmpty)

    // When - the server gains the feature, seen at the next connection
    control.listsApnsFeature = true
    try await registrar.syncOnConnection()

    // Then
    #expect(control.sent.map(\.type) == [Self.pushRegister])
    #expect(control.sent.first?.member("platform") == "apns")
  }

  // MARK: - The first registration

  @Test(
    "should register on the first push-1 connection after the PIN, replacing the install's token first"
  )
  func firstRegistration() async throws {
    // When
    try await registrar().syncOnConnection()

    // Then - the install's token was replaced, then registered
    #expect(tokenClient.calls == ["delete", "fetch"])
    let frame = try #require(control.sent.first)
    #expect(control.sent.count == 1)
    #expect(frame.type == Self.pushRegister)
    #expect(frame.member("platform") == "apns")
    #expect(frame.member("token") == "token-1")
    #expect(frame.wakes == #"["message"]"#)
    #expect(Set(frame.members.keys) == ["platform", "token", "push_key", "wakes"])
  }

  @Test("should send the key it imported, as 32 bytes in base64url without padding")
  func sentKeyEncoding() async throws {
    // When
    try await registrar().syncOnConnection()

    // Then
    let encoded = try #require(control.sent.first).member("push_key")
    #expect(encoded.count == 43)
    #expect(!encoded.contains("="))
    let frame = try #require(control.sent.first)
    #expect(sentKey(frame) == keystore.keys[.a])
  }

  @Test("should make the key current and record the day and wakes on an ACK")
  func ackMakesKeyCurrent() async throws {
    // When
    try await registrar().syncOnConnection()

    // Then
    let state = store.read()
    #expect(state.currentKey == .a)
    #expect(state.registeredDay == Self.day)
    #expect(state.registeredWakes == [.message])
    #expect(!state.pendingRegister)
    #expect(state.token == "token-1")
    #expect(state.apnsContacted)
    #expect(await tokenClient.isRegistered())
  }

  @Test("should not replace the token again once the install's token was replaced")
  func noSecondReset() async throws {
    // Given
    try markInstallTokenReplaced()

    // When
    try await registrar().syncOnConnection()

    // Then
    #expect(tokenClient.calls == ["fetch"])
    #expect(control.sent.count == 1)
  }

  @Test("should register nothing while message notifications cannot show")
  func nothingWhileWakesCannotShow() async throws {
    // Given
    notifier.canShow = false

    // When
    try await registrar().syncOnConnection()

    // Then
    #expect(control.sent.isEmpty)
    #expect(tokenClient.calls.isEmpty)
  }

  @Test("should register message wakes on the next sync once notifications are allowed")
  func registersOnceNotificationsAreAllowed() async throws {
    // Given - the connection's own pass ran while the permission dialog was still open
    notifier.canShow = false
    let registrar = registrar()
    try await registrar.syncOnConnection()
    #expect(control.sent.isEmpty)

    // When - the user taps Allow, which brings the registration up to date on the same connection
    notifier.canShow = true
    try await registrar.syncOnConnection()

    // Then
    #expect(control.sentTypes == [Self.pushRegister])
    #expect(store.read().registeredWakes == [.message])
  }

  // MARK: - When it registers again

  @Test("should send nothing while the registration is current")
  func nothingWhileCurrent() async throws {
    // Given
    try registered()
    today = Self.day + 6

    // When
    try await registrar().syncOnConnection()

    // Then
    #expect(control.sent.isEmpty)
    #expect(tokenClient.calls.isEmpty)
  }

  @Test("should refresh after 7 days with a fresh key in the other slot")
  func refreshAfterSevenDays() async throws {
    // Given
    try registered(.a)
    let oldKey = keystore.keys[.a]
    today = Self.day + 7

    // When
    try await registrar().syncOnConnection()

    // Then - B became current and A was deleted
    let frame = try #require(control.sent.first)
    let sent = try #require(sentKey(frame))
    #expect(control.sent.count == 1)
    #expect(sent != oldKey)
    #expect(sent == keystore.keys[.b])
    #expect(store.read().currentKey == .b)
    #expect(store.read().registeredDay == Self.day + 7)
    #expect(keystore.keys[.a] == nil)
  }

  @Test("should keep the key rings come under until they are registered under the new one")
  func ringsKeepTheirKey() async throws {
    // Given - rings registered under A
    let registrar = registrar()
    try await registrar.syncOnConnection()
    await registrar.setVoipToken("voip-token")
    #expect(control.sent.map { $0.member("platform") } == ["apns", "apns-voip"])
    let ringKey = try #require(keystore.keys[.a])

    // When - the refresh is ACKed and the ring registration after it is refused, and once more
    // with another registration due
    today = Self.day + 7
    for _ in 0..<2 {
      control.clearSent()
      control.enqueue(.acked)
      control.enqueue(.nacked(code: .rateLimited, retryAfterSeconds: 60))
      try store.update { $0.requestingRegister() }
      try await registrar.syncOnConnection()

      // Then - both frames carry the current key, and the one rings come under is still there
      #expect(control.sent.map { $0.member("platform") } == ["apns", "apns-voip"])
      #expect(control.sent.map(sentKey) == [keystore.keys[.b], keystore.keys[.b]])
      #expect(store.read().currentKey == .b)
      #expect(keystore.keys[.a] == ringKey)
    }

    // When - the next connection
    control.clearSent()
    try await registrar.syncOnConnection()

    // Then - only the ring registration was owed, and its ACK ends the old key
    #expect(control.sent.map { $0.member("platform") } == ["apns-voip"])
    #expect(control.sent.first.flatMap(sentKey) == keystore.keys[.b])
    #expect(keystore.keys[.a] == nil)

    // And nothing more is sent on this connection
    control.clearSent()
    try await registrar.syncOnConnection()
    await registrar.setVoipToken("voip-token")
    #expect(control.sent.isEmpty)
  }

  @Test("should register rings again once on each connection, under the key they have")
  func ringsOnceAConnection() async throws {
    // Given - both registered today
    let registrar = registrar()
    try await registrar.syncOnConnection()
    await registrar.setVoipToken("voip-token")
    let key = try #require(keystore.keys[.a])
    control.clearSent()

    // When - a new connection, where the first try is refused
    control.reconnect()
    control.enqueue(.nacked(code: .rateLimited, retryAfterSeconds: 60))
    for _ in 0..<3 { try await registrar.syncOnConnection() }
    await registrar.setVoipToken("voip-token")

    // Then
    #expect(control.sent.map { $0.member("platform") } == ["apns-voip", "apns-voip"])
    #expect(control.sent.map(sentKey) == [key, key])
    #expect(keystore.keys[.a] == key)
  }

  @Test("should refresh when the clock went back before the registration day")
  func refreshWhenClockWentBack() async throws {
    // Given
    try registered(day: Self.day)
    today = Self.day - 1

    // When
    try await registrar().syncOnConnection()

    // Then
    #expect(control.sentTypes == [Self.pushRegister])
  }

  @Test("should register again when pending-register is set")
  func registerWhenPending() async throws {
    // Given - a new token arrived, or a wake opened under neither slot
    try registered()
    try store.update { $0.requestingRegister() }

    // When
    try await registrar().syncOnConnection()

    // Then
    #expect(control.sentTypes == [Self.pushRegister])
    #expect(!store.read().pendingRegister)
  }

  @Test(
    "should unregister apns when message notifications can no longer show, and register again when they can"
  )
  func unregisterWhenWakesCannotShow() async throws {
    // Given
    try registered()
    notifier.canShow = false

    // When
    let registrar = registrar()
    try await registrar.syncOnConnection()

    // Then
    #expect(control.sentTypes == [Self.pushUnregister])
    #expect(control.sent.first?.member("platform") == "apns")
    let state = store.read()
    #expect(state.registeredWakes.isEmpty)
    #expect(state.currentKey == nil)
    #expect(state.registeredDay == nil)
    #expect(keystore.keys.isEmpty)

    // When - the user allows them again
    notifier.canShow = true
    try await registrar.syncOnConnection()

    // Then
    #expect(control.sentTypes == [Self.pushUnregister, Self.pushRegister])
    #expect(store.read().registeredWakes == [.message])
  }

  @Test("should register the rings only once the mediator took the messages off")
  func ringsAfterTheMessages() async throws {
    // Given - registered, then notifications refused, and PushKit's token of the next launch
    try registered()
    notifier.canShow = false
    let registrar = registrar()
    await registrar.setVoipToken("voip-token")
    #expect(control.sent.isEmpty)

    // When - the unregister is not answered, and on the next connection it is
    control.enqueue(.timedOut)
    try await registrar.syncOnConnection()
    #expect(control.sentTypes == [Self.pushUnregister])
    try await registrar.syncOnConnection()

    // Then - `apns` takes `apns-voip` with it at the mediator, so the rings follow it
    #expect(
      control.sentTypes == [Self.pushUnregister, Self.pushUnregister, Self.pushRegister])
    #expect(control.sent.map { $0.member("platform") } == ["apns", "apns", "apns-voip"])
    #expect(control.sent.last.flatMap(sentKey) == keystore.keys[.a])
    #expect(store.read().voip?.token == "voip-token")
  }

  @Test("should register the rings alone, once a connection, with notifications refused")
  func ringsWithoutNotifications() async throws {
    // Given - a fresh install whose user refused notifications
    notifier.canShow = false
    let registrar = registrar()
    await registrar.setVoipToken("voip-token")

    // When - the first connection, and it stays up
    try await registrar.syncOnConnection()
    try await registrar.syncOnConnection()

    // Then - no APNs token, no `apns` registration
    #expect(control.sent.map { $0.member("platform") } == ["apns-voip"])
    #expect(control.sent.first?.wakes == #"["ring"]"#)
    #expect(tokenClient.calls.isEmpty)
    let key = try #require(keystore.keys[.a])

    // When - a reconnect, and then a restart of the app
    control.reconnect()
    try await registrar.syncOnConnection()
    let restarted = self.registrar()
    await restarted.setVoipToken("voip-token")

    // Then - under the key it has
    #expect(control.sent.map(sentKey) == [key, key, key])
    #expect(keystore.keys == [.a: key])
  }

  @Test("should keep the rings' key while the messages take the other one, once allowed")
  func messagesAllowedAfterRings() async throws {
    // Given - rings alone
    notifier.canShow = false
    let registrar = registrar()
    await registrar.setVoipToken("voip-token")
    try await registrar.syncOnConnection()
    let ringKey = try #require(keystore.keys[.a])
    control.clearSent()

    // When - the user allows notifications, and the rings' move is refused
    notifier.canShow = true
    control.enqueue(.acked)
    control.enqueue(.nacked(code: .rateLimited, retryAfterSeconds: 60))
    try await registrar.syncOnConnection()

    // Then
    #expect(control.sent.map { $0.member("platform") } == ["apns", "apns-voip"])
    #expect(store.read().currentKey == .b)
    #expect(keystore.keys[.a] == ringKey)

    // When - they move
    try await registrar.syncOnConnection()

    // Then
    #expect(control.sent.last.flatMap(sentKey) == keystore.keys[.b])
    #expect(keystore.keys[.a] == nil)
  }

  @Test("should register no rings after a logout until the next connection")
  func noRingsForTheAccountThatLeft() async throws {
    // Given - rings alone
    notifier.canShow = false
    let registrar = registrar()
    await registrar.setVoipToken("voip-token")
    try await registrar.syncOnConnection()
    await registrar.removeRegistration()
    control.clearSent()

    // When - PushKit hands a token while the old socket is still up
    await registrar.setVoipToken("voip-token-2")
    #expect(control.sent.isEmpty)

    // Then - the next account's first connection registers it
    control.reconnect()
    try await registrar.syncOnConnection()
    #expect(control.sent.map { $0.member("platform") } == ["apns-voip"])
  }

  @Test("should register messages and then rings again after an unregister with no answer")
  func registerAgainAfterAnUnansweredUnregister() async throws {
    // Given - notifications off, the unregister unanswered, and a new PushKit token meanwhile
    try registered()
    let registrar = registrar()
    await registrar.setVoipToken("voip-token")
    control.clearSent()
    notifier.canShow = false
    control.enqueue(.timedOut)
    try await registrar.syncOnConnection()
    await registrar.setVoipToken("voip-token-2")
    #expect(control.sentTypes == [Self.pushUnregister])

    // When
    control.clearSent()
    notifier.canShow = true
    try await registrar.syncOnConnection()

    // Then
    #expect(control.sentTypes == [Self.pushRegister, Self.pushRegister])
    #expect(control.sent.map { $0.member("platform") } == ["apns", "apns-voip"])
  }

  @Test("should never register a ring")
  func neverRing() async throws {
    // When - the first registration, a refresh and a re-registration
    let registrar = registrar()
    try await registrar.syncOnConnection()
    today += 7
    try await registrar.syncOnConnection()
    try store.update { $0.requestingRegister() }
    try await registrar.syncOnConnection()

    // Then
    #expect(control.sent.count == 3)
    for frame in control.sent {
      #expect(frame.wakes == #"["message"]"#)
    }
  }

  // MARK: - Each answer to push-register

  @Test("should mint a fresh id and a fresh key for every attempt")
  func freshIdAndKey() async throws {
    // Given - the first attempt goes unanswered
    control.enqueue(.timedOut)
    let registrar = registrar()

    // When - this connection, then the next
    try await registrar.syncOnConnection()
    try await registrar.syncOnConnection()

    // Then
    let sent = control.sent
    try #require(sent.count == 2)
    #expect(sent[0].id != sent[1].id)
    #expect(sent[0].member("push_key") != sent[1].member("push_key"))
  }

  @Test(
    "should replace the token and register the new one when the token is registered elsewhere")
  func forbiddenReplacesToken() async throws {
    // Given - a replacement that hands out a new token, as FCM always does
    tokenClient.rotates = true
    try registered()
    try store.update { $0.requestingRegister() }
    control.enqueue(.nacked(code: .forbidden, retryAfterSeconds: nil))

    // When
    try await registrar().syncOnConnection()

    // Then - deleteToken, a fresh token, and its registration on the same connection
    #expect(tokenClient.calls == ["fetch", "delete", "fetch", "fetch"])
    #expect(control.sent.map { $0.member("token") } == ["token-1", "token-2"])
    #expect(store.read().token == "token-2")
    #expect(!store.read().pendingRegister)
  }

  @Test(
    "should replace the token and register the new one when the mediator finds the body invalid")
  func invalidReplacesToken() async throws {
    // Given - a replacement that hands out a new token, as FCM always does
    tokenClient.rotates = true
    try registered()
    try store.update { $0.requestingRegister() }
    control.enqueue(.nacked(code: .invalid, retryAfterSeconds: nil))

    // When
    try await registrar().syncOnConnection()

    // Then
    #expect(control.sent.map { $0.member("token") } == ["token-1", "token-2"])
    #expect(!store.read().pendingRegister)
  }

  @Test("should replace the token once per connection")
  func replaceOncePerConnection() async throws {
    // Given - a replacement that hands out a new token, as FCM always does
    tokenClient.rotates = true
    try registered()
    try store.update { $0.requestingRegister() }
    control.enqueue(.nacked(code: .forbidden, retryAfterSeconds: nil))
    control.enqueue(.nacked(code: .forbidden, retryAfterSeconds: nil))

    // When
    try await registrar().syncOnConnection()

    // Then
    #expect(control.sent.count == 2)
    #expect(store.read().pendingRegister)
    #expect(store.read().currentKey == .a)
  }

  @Test("should leave a rate-limited registration for a later connection")
  func rateLimited() async throws {
    try await assertLeftForLaterConnection(.nacked(code: .rateLimited, retryAfterSeconds: 600))
  }

  @Test(
    "should leave a registration refused as unavailable with a retry time for a later connection")
  func unavailableWithRetry() async throws {
    try await assertLeftForLaterConnection(.nacked(code: .unavailable, retryAfterSeconds: 30))
  }

  @Test("should not resend an overtaken registration, nor make its key current")
  func overtaken() async throws {
    try await assertLeftForLaterConnection(.nacked(code: .unavailable, retryAfterSeconds: nil))
  }

  @Test("should leave a registration for a later connection on every other refusal")
  func otherRefusals() async throws {
    for code in [NackCode.staleSession, .replayed, .tooLarge, .gone, .notCallable] {
      try await assertLeftForLaterConnection(
        .nacked(code: code, retryAfterSeconds: nil), reset: true)
    }
  }

  @Test("should leave an unanswered registration for a later connection")
  func unanswered() async throws {
    try await assertLeftForLaterConnection(.timedOut)
  }

  @Test("should leave a registration whose connection was lost for a later connection")
  func connectionLost() async throws {
    try await assertLeftForLaterConnection(.connectionLost)
  }

  @Test("should leave a registration that was never written for a later connection")
  func neverWritten() async throws {
    for reason in ControlResult.Reason.allCases {
      try await assertLeftForLaterConnection(.notSent(reason), reset: true)
    }
  }

  @Test("should leave a registration answered with a content reply for a later connection")
  func contentReply() async throws {
    try await assertLeftForLaterConnection(
      .replied(type: "https://didcomm.org/navia/1.0/other", body: "{}"))
  }

  /// A 7-day refresh of a registration current under A gets `answer`: on this connection nothing
  /// more is sent, A stays current and keeps its key, and the attempt's key in B does not become
  /// current; the next connection sends a new frame, with a fresh id and a fresh key.
  private func assertLeftForLaterConnection(
    _ answer: ControlResult, reset: Bool = false,
    sourceLocation: SourceLocation = #_sourceLocation
  ) async throws {
    if reset {
      control.clearSent()
      control.clearAnswers()
      keystore.reset()
    }
    try registered(.a)
    today = Self.day + 7
    control.enqueue(answer)
    let registrar = registrar()

    try await registrar.syncOnConnection()

    #expect(
      control.sent.count == 1, "\(answer): frames on this connection",
      sourceLocation: sourceLocation)
    let state = store.read()
    #expect(state.currentKey == .a, "\(answer): the current key", sourceLocation: sourceLocation)
    #expect(
      keystore.keys[.a] != nil, "\(answer): the current key was deleted",
      sourceLocation: sourceLocation)
    #expect(
      state.pendingRegister, "\(answer): no registration left pending",
      sourceLocation: sourceLocation)
    #expect(
      state.registeredDay == Self.day, "\(answer): the day moved", sourceLocation: sourceLocation)

    try await registrar.syncOnConnection()

    let sent = control.sent
    try #require(
      sent.count == 2, "\(answer): no new frame on the next connection",
      sourceLocation: sourceLocation)
    #expect(sent[0].id != sent[1].id, sourceLocation: sourceLocation)
    #expect(
      sent[0].member("push_key") != sent[1].member("push_key"), sourceLocation: sourceLocation)
    #expect(store.read().currentKey == .b, sourceLocation: sourceLocation)
    #expect(!store.read().pendingRegister, sourceLocation: sourceLocation)
    today = Self.day
  }

  @Test("should keep a request that came in while the frame was out")
  func requestDuringFrame() async throws {
    // Given - APNs hands over a new token while the registration waits for its answer
    let answer = TestGate()
    control.pending = answer
    let registrar = registrar()
    let sync = Task { try await registrar.syncOnConnection() }
    #expect(await waitUntil { control.sent.count == 1 })
    tokenClient.current = "token-new"
    PushWakeHandler(store: store, keys: keys).onNewToken("token-new")

    // When - the first registration is ACKed
    control.pending = nil
    answer.open()
    try await sync.value

    // Then - the new token is registered right after, on the same connection
    #expect(control.sent.map { $0.member("token") } == ["token-1", "token-new"])
    #expect(!store.read().pendingRegister)
  }

  // MARK: - One frame at a time

  @Test("should send the next push frame only once the previous one is answered")
  func oneFrameAtATime() async throws {
    // Given - a registration waiting for its answer
    let answer = TestGate()
    control.pending = answer
    let registrar = registrar()
    let sync = Task { try await registrar.syncOnConnection() }
    #expect(await waitUntil { control.sent.count == 1 })

    // When - the level moves to maximum meanwhile
    try await moveLevel(registrar, pushAllowed: false)
    #expect(await waitUntil { registrar.startedSyncCount == 2 })

    // Then - nothing more is written while the first frame waits
    #expect(control.sentTypes == [Self.pushRegister])

    // When - the registration is answered
    control.pending = nil
    answer.open()
    try await sync.value
    await registrar.waitForLaunchedSyncs()

    // Then - the unregister follows it, and the ACKed key did not become current behind the
    // level
    #expect(control.sentTypes == [Self.pushRegister, Self.pushUnregister])
    #expect(control.sent.last?.member("platform") == "*")
    #expect(control.maxInFlight == 1)
    #expect(store.read().currentKey == nil)
  }

  @Test("should send only the latest intent when the level moves twice before an answer")
  func latestIntentOnly() async throws {
    // Given - registered, and an unregister waiting for its answer
    try registered()
    let answer = TestGate()
    control.pending = answer
    let registrar = registrar()
    try await moveLevel(registrar, pushAllowed: false)
    #expect(await waitUntil { control.sent.count == 1 })
    #expect(control.sentTypes == [Self.pushUnregister])

    // When - push withdrawn and allowed again before the answer
    try await moveLevel(registrar, pushAllowed: true)
    let state = store.read()

    // Then - the later action cleared the other
    #expect(state.pendingRegister)
    #expect(!state.pendingUnregister)

    // When
    control.pending = nil
    answer.open()
    await registrar.waitForLaunchedSyncs()

    // Then - a registration built from the intent now: with a fresh token and key
    #expect(control.sentTypes == [Self.pushUnregister, Self.pushRegister])
    #expect(!store.read().pendingRegister)
    #expect(!store.read().pendingUnregister)
  }
}
