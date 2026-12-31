import Darwin
import Foundation
import NyxDomain
import NyxLogicTestSupport
import Security
import Testing
import notify

@testable import NyxPushCore

/// Pins what a wake shows (`docs/protocols/push.md`, "The push", plan O3 and R8): the
/// text of each kind it carries, or the neutral "New message" when it cannot be read, and nothing
/// else. The states it may write are pending-register, when its payload opens under neither device
/// push key slot or the Keychain can read neither, and the kinds the alert shows. A push that is
/// not a version 1 wake is delivered as it was sent; every wake while the registration is being withdrawn,
/// and every wake while a logout's clean-up is owed, shows the neutral text and writes nothing,
/// since an APNs alert always shows. Nothing here dials or touches the socket, the database or
/// Navia: the handler is built from the push state and the device push keys alone.
///
/// The port of nyx-android's `PushWakeHandlerTest`; `should post New message when FCM dropped
/// wakes` has no APNs counterpart. The cases under "iOS" pin the kinds still shown, each handed
/// the alert on screen as the extension reads it back. Serialized, since the notification of a
/// cancelled ring goes to the whole system, other tests included.
@Suite(.serialized)
final class PushWakeHandlerTests {
  private let folder = TemporaryFolder()
  private var base: URL { folder.url.appending(path: "Application Support") }
  private let keystore = InMemoryPushKeyStore()
  private var store: PushStateStore { PushStateStore(baseDirectory: base) }
  private var handler: PushWakeHandler {
    PushWakeHandler(store: store, keys: DevicePushKeys(store: keystore))
  }

  private static let key: [UInt8] = (1...32).map(UInt8.init)
  private static let pending = [UInt8](repeating: 0x42, count: 32)
  private static let foreign = [UInt8](repeating: 0x77, count: 32)

  private func registeredUnder(_ slot: DevicePushKeySlot, key: [UInt8] = key) throws {
    keystore.importRaw(key, at: slot)
    try store.update { state in
      var next = state
      next.currentKey = slot
      next.registeredDay = 20_000
      next.registeredWakes = [.message]
      return next
    }
  }

  private func stateFileBytes() -> Data? {
    try? Data(contentsOf: base.appending(path: "push/state"))
  }

  /// Withdraws the registration, or asks for it, as a change of the privacy level does.
  private func turn(on: Bool) throws {
    try store.update { state in
      var next = state
      next.pendingUnregister = !on
      return next
    }
  }

  /// What `body` returns while another process holds the push state lock past the wait of the
  /// handler it is handed, so no update of that handler gets through.
  private func whileLocked<T>(_ body: (PushWakeHandler) throws -> T) throws -> T {
    let descriptor = open(
      base.appending(path: "push/state.lock").path(percentEncoded: false), O_RDWR)
    try #require(descriptor >= 0)
    defer { close(descriptor) }
    try #require(flock(descriptor, LOCK_EX) == 0)
    return try body(
      PushWakeHandler(
        store: PushStateStore(baseDirectory: base, lockWait: .milliseconds(50)),
        keys: DevicePushKeys(store: keystore)))
  }

  // MARK: - Readable wakes

  @Test("should show the chat kind for a chat wake")
  func chatWake() throws {
    try registeredUnder(.a)

    #expect(
      handler.onMessage(try wake(key: Self.key, kinds: 0x01), onScreen: nil)
        == .kinds([.chat]))
  }

  @Test("should show each kind's text for a coalesced wake")
  func coalesced() throws {
    try registeredUnder(.a)

    let alert = handler.onMessage(try wake(key: Self.key, kinds: 0x09), onScreen: nil)

    #expect(alert == .kinds([.chat, .connection]))
  }

  @Test("should show again for a duplicate wake")
  func duplicate() throws {
    try registeredUnder(.a)

    let first = handler.onMessage(try wake(key: Self.key, kinds: 0x01), onScreen: nil)
    let second = handler.onMessage(try wake(key: Self.key, kinds: 0x01), onScreen: nil)

    #expect([first, second] == [.kinds([.chat]), .kinds([.chat])])
  }

  @Test("should open a wake sealed under the pending key")
  func pendingKey() throws {
    // Given - A is current; the attempt in flight stored its key in B
    try registeredUnder(.a)
    keystore.importRaw(Self.pending, at: .b)

    // When
    let alert = handler.onMessage(try wake(key: Self.pending, kinds: 0x08), onScreen: nil)

    // Then
    #expect(alert == .kinds([.connection]))
    #expect(!store.read().pendingRegister)
  }

  @Test("should write only the kinds shown for a wake it reads")
  func readableWritesKindsOnly() throws {
    // Given
    try registeredUnder(.a)
    let before = store.read()

    // When
    let alert = handler.onMessage(try wake(key: Self.key, kinds: 0x01), onScreen: nil)

    // Then - nothing but the kinds shown changed
    var expected = before
    expected.kindsShown = [.chat]
    #expect(store.read() == expected)

    // And - the same wake again, while its alert shows, has nothing new to write
    let bytes = try #require(stateFileBytes())
    _ = handler.onMessage(try wake(key: Self.key, kinds: 0x01), onScreen: alert)
    #expect(stateFileBytes() == bytes)
  }

  // MARK: - Cancel

  private static let ringId: [UInt8] = (0xa0...0xa7).map(UInt8.init)
  private static let ringIdHex = "a0a1a2a3a4a5a6a7"

  /// Whether a Darwin notification of `PushWakeHandler.ringCancelled` was posted since the last
  /// call.
  private func posted(_ body: () throws -> Void) throws -> Bool {
    var token: Int32 = 0
    #expect(notify_register_check(PushWakeHandler.ringCancelled, &token) == 0)
    defer { notify_cancel(token) }
    var changed: Int32 = 0
    notify_check(token, &changed)
    try body()
    // The post returns before the system has marked it, so one check can come too early
    let deadline = Date().addingTimeInterval(0.2)
    repeat { notify_check(token, &changed) } while changed == 0 && Date() < deadline
    return changed != 0
  }

  private func cancel(woken: UInt8 = 0, onScreen: WakeAlert? = nil) throws -> WakeAlert {
    handler.onMessage(
      try wake(key: Self.key, kinds: 0x10 | woken, ringId: Self.ringId), onScreen: onScreen)
  }

  @Test("should show Missed call for a cancel, record its ring and tell the running app")
  func cancelShowsMissedCall() throws {
    try registeredUnder(.a)

    var alert: WakeAlert?
    let told = try posted { alert = try cancel() }

    #expect(alert == .kinds([.missedCall]))
    #expect(store.read().cancelledRings.map(\.id) == [Self.ringIdHex])
    #expect(told)
  }

  @Test("should show the kinds woken beside a cancel with Missed call")
  func cancelKeepsTheWokenKinds() throws {
    try registeredUnder(.a)

    #expect(try cancel(woken: 0x01) == .kinds([.chat, .missedCall]))
  }

  @Test("should show Call ended for a cancel of a ring the app ended, and not tell the app")
  func cancelOfAFinishedRing() throws {
    try registeredUnder(.a)
    handler.ringFinished(Self.ringIdHex)

    var alert: WakeAlert?
    let told = try posted { alert = try cancel() }

    #expect(alert == .kinds([.callEnded]))
    #expect(store.read().cancelledRings.isEmpty)
    #expect(!told)
  }

  @Test("should leave Call ended out when the cancel carries a message wake")
  func finishedCancelWithAWake() throws {
    try registeredUnder(.a)
    handler.ringFinished(Self.ringIdHex)

    #expect(try cancel(woken: 0x01) == .kinds([.chat]))
  }

  @Test("should show a cancel as New message and write nothing while the logout is not done")
  func cancelAfterLogout() throws {
    try registeredUnder(.a)
    try store.update { state in
      var next = state
      next.pendingLogoutCleanUp = true
      return next
    }

    var alert: WakeAlert?
    let told = try posted { alert = try cancel() }

    #expect(alert == .neutralUnrecorded)
    #expect(store.read().cancelledRings.isEmpty)
    #expect(!told)
  }

  @Test("should call a ring cancelled or finished once the extension or the app recorded it")
  func ringVerdictAfterEnd() throws {
    try registeredUnder(.a)
    let ring = try wake(key: Self.key, kinds: 0x04, ringId: Self.ringId)
    #expect(handler.ringVerdict(ring) == .ring(id: Self.ringIdHex))

    _ = try cancel()
    #expect(handler.ringVerdict(ring) == .cancelled)

    try store.update { state in
      var next = state
      next.cancelledRings = []
      return next
    }
    handler.ringFinished(Self.ringIdHex)
    #expect(handler.ringVerdict(ring) == .cancelled)
  }

  @Test("should hand a ring its dismiss token, and none for a ring that is over or has no secret")
  func ringVerdictDismissToken() throws {
    try registeredUnder(.a)
    let secret: [UInt8] = (0xb0...0xb7).map(UInt8.init)
    let ring = try wake(key: Self.key, kinds: 0x04, ringId: Self.ringId, secret: secret)

    #expect(
      handler.ringVerdict(ring)
        == .ring(id: Self.ringIdHex, dismiss: DismissToken(Self.ringId + secret)))
    #expect(
      handler.ringVerdict(try wake(key: Self.key, kinds: 0x04, ringId: Self.ringId))
        == .ring(id: Self.ringIdHex, dismiss: nil))
    handler.ringFinished(Self.ringIdHex)
    #expect(handler.ringVerdict(ring) == .cancelled)
  }

  @Test("should not ring for an account whose logout clean-up is still owed")
  func ringVerdictAfterLogout() throws {
    try registeredUnder(.a)
    try store.update { _ in .loggedOutCleanUpOwed }

    let ring = try wake(key: Self.key, kinds: 0x04, ringId: Self.ringId)

    #expect(handler.ringVerdict(ring) == .unreadable)
  }

  @Test("should not call a message wake or a cancel a ring")
  func ringVerdictOfOtherWakes() throws {
    try registeredUnder(.a)

    #expect(handler.ringVerdict(try wake(key: Self.key, kinds: 0x01)) == .notARing)
    #expect(
      handler.ringVerdict(try wake(key: Self.key, kinds: 0x10, ringId: Self.ringId)) == .notARing)
  }

  @Test("should carry no Call ended into the alert of a later wake")
  func callEndedIsNotCarriedOn() throws {
    try registeredUnder(.a)
    handler.ringFinished(Self.ringIdHex)
    let ended = try cancel()
    #expect(ended == .kinds([.callEnded]))

    let next = handler.onMessage(try wake(key: Self.key, kinds: 0x01), onScreen: ended)

    #expect(next == .kinds([.chat]))
  }

  @Test("should give a ring with no id no id, and ignore a cancel that has none")
  func zeroRingId() throws {
    try registeredUnder(.a)
    let none = [UInt8](repeating: 0, count: 8)

    #expect(
      handler.ringVerdict(try wake(key: Self.key, kinds: 0x04, ringId: none)) == .ring(id: nil))
    #expect(
      handler.onMessage(try wake(key: Self.key, kinds: 0x10, ringId: none), onScreen: nil)
        == .neutral)
    #expect(store.read().cancelledRings.isEmpty)
  }

  @Test("should not hold a ring against its id once the mark is older than two minutes")
  func staleMarkIsIgnored() throws {
    try registeredUnder(.a)
    let at = Date(timeIntervalSince1970: 1_000)
    _ = handler.onMessage(
      try wake(key: Self.key, kinds: 0x10, ringId: Self.ringId), onScreen: nil, now: at)
    let ring = try wake(key: Self.key, kinds: 0x04, ringId: Self.ringId)

    #expect(handler.ringVerdict(ring, now: at.addingTimeInterval(119)) == .cancelled)
    #expect(
      handler.ringVerdict(ring, now: at.addingTimeInterval(121)) == .ring(id: Self.ringIdHex))
  }

  @Test("should list only the rings cancelled within the window")
  func recentCancelledRings() throws {
    try registeredUnder(.a)
    let at = Date(timeIntervalSince1970: 1_000)
    _ = handler.onMessage(
      try wake(key: Self.key, kinds: 0x10, ringId: Self.ringId), onScreen: nil, now: at)

    #expect(
      handler.cancelledRings(withinMs: 60_000, now: at.addingTimeInterval(59))
        == [Self.ringIdHex])
    #expect(handler.cancelledRings(withinMs: 60_000, now: at.addingTimeInterval(61)).isEmpty)
  }

  // MARK: - Unreadable wakes

  @Test("should show New message and never a ring for a ring wake")
  func ringWake() throws {
    try registeredUnder(.a)

    let alert = handler.onMessage(try wake(key: Self.key, kinds: 0x04), onScreen: nil)

    #expect(alert == .neutral)
    // A wake that opened sets nothing.
    #expect(!store.read().pendingRegister)
  }

  @Test("should show New message for zero kinds, an unknown bit and an unknown format")
  func unknownContents() throws {
    try registeredUnder(.a)

    let alerts = [
      handler.onMessage(try wake(key: Self.key, kinds: 0x00), onScreen: nil),
      handler.onMessage(try wake(key: Self.key, kinds: 0x20), onScreen: nil),
      handler.onMessage(try wake(key: Self.key, kinds: 0x01, format: 0x02), onScreen: nil),
    ]

    #expect(alerts == [WakeAlert](repeating: .neutral, count: 3))
    #expect(!store.read().pendingRegister)
  }

  @Test("should show New message and set pending-register for a wake that opens under neither slot")
  func neitherSlot() throws {
    // Given
    try registeredUnder(.a)
    let requestsBefore = store.read().registerRequests

    // When - sealed under a key the app no longer holds
    let alert = handler.onMessage(try wake(key: Self.foreign, kinds: 0x01), onScreen: nil)

    // Then
    #expect(alert == .neutral)
    let state = store.read()
    #expect(state.pendingRegister)
    #expect(state.registerRequests == requestsBefore + 1)
    // Only pending-register and the kinds shown changed.
    #expect(state.currentKey == .a)
  }

  @Test("should treat a damaged payload as one that opens under neither slot")
  func damagedPayload() throws {
    try registeredUnder(.a)

    let alert = handler.onMessage(["v": "1", "p": "not a payload"], onScreen: nil)

    #expect(alert == .neutral)
    #expect(store.read().pendingRegister)
  }

  @Test("should set pending-register when it holds no device push key but a token")
  func noKeyButAToken() throws {
    // Given - a token was recorded, no registration was ACKed yet
    handler.onNewToken("a-token")
    try store.update { state in
      var next = state
      next.pendingRegister = false
      return next
    }

    // When
    let alert = handler.onMessage(try wake(key: Self.key, kinds: 0x01), onScreen: nil)

    // Then
    #expect(alert == .neutral)
    #expect(store.read().pendingRegister)
  }

  @Test(
    "should show the neutral text and write nothing at an install with no token, registration or key"
  )
  func erasedInstall() throws {
    // Given - the state of a fresh install, and of one whose data a duress PIN erased
    try #require(stateFileBytes() == nil)

    // When - a readable wake, an unreadable one and a damaged one
    let alerts = [
      handler.onMessage(try wake(key: Self.key, kinds: 0x01), onScreen: nil),
      handler.onMessage(["v": "1", "p": "not a payload"], onScreen: nil),
    ]

    // Then - only the neutral text, which an APNs alert always shows, and no push state
    #expect(alerts == [WakeAlert](repeating: .neutralUnrecorded, count: 2))
    #expect(stateFileBytes() == nil)
  }

  @Test("should show the neutral text and write nothing after the push state was cleared")
  func clearedInstall() throws {
    // Given - a registered install whose push state and keys are then erased
    try registeredUnder(.a)
    try FileManager.default.removeItem(at: base.appending(path: "push"))
    try keystore.deleteKey(at: .a)

    // When
    let alert = handler.onMessage(try wake(key: Self.key, kinds: 0x01), onScreen: nil)

    // Then
    #expect(alert == .neutralUnrecorded)
    #expect(stateFileBytes() == nil)
  }

  @Test("should still show New message when pending-register cannot be written")
  func unwritable() throws {
    // Given - a state that shows wakes, so the wake gets past the read to the write, which the
    // other process's lock holds off. Android's setup, a file where the base directory goes, makes
    // the read fail here too, and a state that cannot be read shows no wakes.
    try registeredUnder(.a)
    try #require(store.read().showsWakes)
    let before = try #require(stateFileBytes())

    // When - a wake that opens under neither slot, which asks for a registration
    let alert = try whileLocked { locked in
      locked.onMessage(try wake(key: Self.foreign, kinds: 0x01), onScreen: nil)
    }

    // Then - the neutral text, which the state does not hold, and the state as it was
    #expect(alert == .neutralUnrecorded)
    #expect(stateFileBytes() == before)
  }

  @Test("should still show a readable wake's kinds when they cannot be written")
  func unwritableReadable() throws {
    // Given - a connection alert on screen, recorded; then the lock held past the wait
    try registeredUnder(.a)
    let connection = handler.onMessage(try wake(key: Self.key, kinds: 0x08), onScreen: nil)
    let before = try #require(stateFileBytes())

    // When - a chat wake, with no alert on screen and with the connection alert on screen
    let alerts = try whileLocked { locked in
      [
        locked.onMessage(try wake(key: Self.key, kinds: 0x01), onScreen: nil),
        locked.onMessage(try wake(key: Self.key, kinds: 0x01), onScreen: connection),
      ]
    }

    // Then - its own kinds, beside those still shown, marked as not recorded
    #expect(
      alerts == [
        .kinds([.chat], unrecorded: [.chat]),
        .kinds([.chat, .connection], unrecorded: [.chat]),
      ])
    #expect(stateFileBytes() == before)
  }

  @Test("should still try the other slot when the Keychain cannot read the current one")
  func currentUnreadable() throws {
    // Given - A is current but its item cannot be read; the wake is sealed under the key in B
    try registeredUnder(.a)
    keystore.importRaw(Self.pending, at: .b)
    keystore.makeUnreadable(.a, .status(errSecInteractionNotAllowed))

    // When
    let alert = handler.onMessage(try wake(key: Self.pending, kinds: 0x01), onScreen: nil)

    // Then
    #expect(alert == .kinds([.chat]))
    #expect(!store.read().pendingRegister)
  }

  @Test("should show New message and set pending-register when the Keychain can read neither slot")
  func bothUnreadable() throws {
    // Given
    try registeredUnder(.a)
    keystore.makeUnreadable(.a, .status(errSecInteractionNotAllowed))
    keystore.makeUnreadable(.b, .unexpectedValue)

    // When
    let alert = handler.onMessage(try wake(key: Self.key, kinds: 0x01), onScreen: nil)

    // Then - as for a wake that opens under neither: the next connection registers a fresh key
    #expect(alert == .neutral)
    #expect(store.read().pendingRegister)
  }

  // MARK: - Not a wake, and off

  @Test("should leave a push that is not a version 1 wake as it was sent")
  func notAWake() throws {
    try registeredUnder(.a)
    let before = try #require(stateFileBytes())

    let alerts = [
      handler.onMessage(["v": "2", "p": "x"], onScreen: nil),
      handler.onMessage(["other": "data"], onScreen: .kinds([.chat])),
    ]

    #expect(alerts == [.asSent, .asSent])
    #expect(stateFileBytes() == before)
  }

  @Test("should show only New message and write nothing while the registration is being withdrawn")
  func off() throws {
    // Given
    try registeredUnder(.a)
    try store.update { state in
      var next = state
      next.pendingUnregister = true
      return next
    }
    let before = try #require(stateFileBytes())

    // When - a readable wake and an unreadable one
    let alerts = [
      handler.onMessage(try wake(key: Self.key, kinds: 0x01), onScreen: nil),
      handler.onMessage(try wake(key: Self.foreign, kinds: 0x01), onScreen: nil),
    ]

    // Then - an APNs alert always shows, so the neutral text, where Android posts nothing
    #expect(alerts == [.neutralUnrecorded, .neutralUnrecorded])
    #expect(stateFileBytes() == before)
    #expect(!store.read().pendingRegister)
  }

  @Test("should show only New message and write nothing while the logout's clean-up is owed")
  func logoutOwed() throws {
    // Given - a logout that could not finish, with the key in A still there
    try registeredUnder(.a)
    try store.update { _ in PushState.loggedOutCleanUpOwed }
    let before = try #require(stateFileBytes())

    // When - a wake that opens and one that does not, both for the account that logged out
    let alerts = [
      handler.onMessage(try wake(key: Self.key, kinds: 0x01), onScreen: nil),
      handler.onMessage(try wake(key: Self.foreign, kinds: 0x01), onScreen: nil),
    ]

    // Then
    #expect(alerts == [.neutralUnrecorded, .neutralUnrecorded])
    #expect(stateFileBytes() == before)
  }

  // MARK: - The token

  @Test("should record a new token and set pending-register")
  func newToken() {
    handler.onNewToken("fresh-token")

    let state = store.read()
    #expect(state.token == "fresh-token")
    #expect(state.apnsContacted)
    #expect(state.pendingRegister)
    #expect(state.registerRequests == 1)
    #expect(state.kindsShown.isEmpty)
  }

  @Test("should leave the state alone for the token it already holds")
  func sameToken() throws {
    try store.update { state in
      var next = state
      next.token = "same-token"
      next.apnsContacted = true
      return next
    }

    handler.onNewToken("same-token")

    #expect(!store.read().pendingRegister)
  }

  @Test("should record no token while the registration is being withdrawn")
  func tokenWhileOff() throws {
    try store.update { state in
      var next = state
      next.pendingUnregister = true
      return next
    }

    handler.onNewToken("fresh-token")

    let state = store.read()
    #expect(state.token == nil)
    #expect(!state.pendingRegister)
    #expect(state.pendingUnregister)
  }

  // MARK: - iOS: the kinds still shown (plan O3)

  @Test("should show the kinds still shown with the new wake's while the earlier alert shows")
  func union() throws {
    try registeredUnder(.a)

    let first = handler.onMessage(try wake(key: Self.key, kinds: 0x01), onScreen: nil)
    let second = handler.onMessage(try wake(key: Self.key, kinds: 0x08), onScreen: first)
    let third = handler.onMessage(try wake(key: Self.key, kinds: 0x01), onScreen: second)

    #expect(first == .kinds([.chat]))
    #expect(second == .kinds([.chat, .connection]))
    #expect(third == .kinds([.chat, .connection]))
    #expect(store.read().kindsShown == [.chat, .connection])
  }

  @Test("should start the kinds afresh once no earlier wake alert shows")
  func afresh() throws {
    try registeredUnder(.a)

    _ = handler.onMessage(try wake(key: Self.key, kinds: 0x01), onScreen: nil)
    // The user swiped the alert away, or the app took it back.
    let alert = handler.onMessage(try wake(key: Self.key, kinds: 0x08), onScreen: nil)

    #expect(alert == .kinds([.connection]))
    #expect(store.read().kindsShown == [.connection])
  }

  @Test("should add New message to the kinds still shown for a wake it cannot read")
  func unreadableJoinsTheUnion() throws {
    try registeredUnder(.a)

    let connection = handler.onMessage(try wake(key: Self.key, kinds: 0x08), onScreen: nil)
    let alert = handler.onMessage(try wake(key: Self.foreign, kinds: 0x01), onScreen: connection)

    #expect(alert == .kinds([.connection, .message]))
    let state = store.read()
    #expect(state.kindsShown == [.connection, .message])
    #expect(state.pendingRegister)
  }

  @Test("should keep the kinds still shown beside New message while off, writing nothing")
  func offKeepsTheUnion() throws {
    // Given - a chat alert showing, then the switch turned off
    try registeredUnder(.a)
    let chat = handler.onMessage(try wake(key: Self.key, kinds: 0x01), onScreen: nil)
    try turn(on: false)
    let before = try #require(stateFileBytes())

    // When
    let alert = handler.onMessage(try wake(key: Self.key, kinds: 0x02), onScreen: chat)

    // Then - the alert it replaces said chat; the straggler adds only the neutral text, which the
    // state does not hold
    #expect(alert == .kinds([.chat, .message], unrecorded: [.message]))
    #expect(stateFileBytes() == before)
  }

  @Test("should leave as it is a state withdrawn while the wake was being opened")
  func offDuringOpen() throws {
    // Given - the app withdraws the registration while the extension opens the wake
    try registeredUnder(.a)
    let store = self.store
    keystore.onRead {
      _ = try? store.update { state in
        var next = state
        next.pendingUnregister = true
        return next
      }
    }

    // When - a wake that opens under no key, which would ask for a registration
    let alert = handler.onMessage(try wake(key: Self.foreign, kinds: 0x01), onScreen: nil)

    // Then - the unregister stays owed, and the straggler shows the neutral text
    #expect(alert == .neutralUnrecorded)
    let state = store.read()
    #expect(state.pendingUnregister)
    #expect(!state.pendingRegister)
    #expect(state.kindsShown.isEmpty)
  }

  @Test("should take the kinds and nothing else from the app's clearing")
  func appClears() throws {
    // Given - the alert shows chat and connection
    try registeredUnder(.a)
    let shown = handler.onMessage(try wake(key: Self.key, kinds: 0x09), onScreen: nil)

    // When - the user opens the chat list, which clears chat
    try store.update { state in
      var next = state
      next.kindsShown.subtract([.chat])
      return next
    }
    let alert = handler.onMessage(try wake(key: Self.key, kinds: 0x01), onScreen: shown)

    // Then - the connection the state still holds shows beside the new chat wake, and nothing the
    // clearing took
    #expect(alert == .kinds([.chat, .connection]))
  }

  @Test("should keep the kinds of an alert whose wake could not record them")
  func unrecordedStays() throws {
    // Given - a chat wake shown while the other process held the lock, so nothing recorded it
    try registeredUnder(.a)
    let chat = try whileLocked { locked in
      locked.onMessage(try wake(key: Self.key, kinds: 0x01), onScreen: nil)
    }
    #expect(store.read().kindsShown.isEmpty)

    // When - a connection wake replaces it, the lock released
    let alert = handler.onMessage(try wake(key: Self.key, kinds: 0x08), onScreen: chat)

    // Then - the chat it replaces still shows, and both are recorded now
    #expect(alert == .kinds([.chat, .connection]))
    #expect(store.read().kindsShown == [.chat, .connection])
  }

  @Test("should bring back no kind the user swiped away beside a straggler's New message")
  func swipedAwayStaysAway() throws {
    // Given - a chat alert the user swiped away, then a wake while the registration is being withdrawn,
    // which shows New message and writes nothing, so the state still holds chat
    try registeredUnder(.a)
    _ = handler.onMessage(try wake(key: Self.key, kinds: 0x01), onScreen: nil)
    try turn(on: false)
    let straggler = handler.onMessage(try wake(key: Self.key, kinds: 0x01), onScreen: nil)
    try turn(on: true)
    #expect(store.read().kindsShown == [.chat])

    // When - a connection wake replaces the straggler's alert
    let alert = handler.onMessage(try wake(key: Self.key, kinds: 0x08), onScreen: straggler)

    // Then - the alert on screen said New message, not chat
    #expect(straggler == .neutralUnrecorded)
    #expect(alert == .kinds([.connection, .message]))
    #expect(store.read().kindsShown == [.connection, .message])
  }

  @Test("should show what the alert cut short by the time budget showed, not what was recorded")
  func expiredAlert() throws {
    // Given - a chat wake recorded, whose alert the time budget cut short: the system shows the
    // neutral text `WakeDelivery.expire()` delivers
    try registeredUnder(.a)
    _ = handler.onMessage(try wake(key: Self.key, kinds: 0x01), onScreen: nil)
    #expect(store.read().kindsShown == [.chat])

    // When
    let alert = handler.onMessage(
      try wake(key: Self.key, kinds: 0x08), onScreen: .neutralUnrecorded)

    // Then
    #expect(alert == .kinds([.connection, .message]))
  }
}
