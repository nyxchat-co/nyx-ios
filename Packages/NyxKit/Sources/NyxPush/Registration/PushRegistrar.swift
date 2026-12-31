import CryptoKit
import Foundation
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxProtocol
import NyxPushCore
import os

/// The push registrar of `docs/protocols/push.md`, "Registration": what this install tells the
/// mediator with `push-register` and `push-unregister`.
///
/// **When it registers.** On each authenticated connection whose session lists `push/1`
/// (`syncOnConnection()`), while the privacy level allows push, when pending-register is set, the
/// computed `wakes` differ from the registered ones, or the last registration is 7 days old or
/// more (a clock that went back counts as old). Standard and Medium allow push, so the first such
/// connection after the PIN registers; Maximum never does. Nothing goes to a mediator that does
/// not list `push/1`, an old one and today's production included, and no token is fetched for it.
/// The same goes for one that does not list `apns/1`, which it lists only when APNs is configured
/// on it: the connection's features are read afresh at each sync, so a server that gains the
/// feature is registered with at its next connection.
///
/// **What it registers.** `platform` `apns`, the APNs device token as hex
/// (`PushTokens.tokenForRegistration()`, which replaces the install's token first at the
/// install's first registration, `docs/protocols/push.md`, "What a woken app does"), a fresh device
/// push key in the slot that is not current, and `wakes`: `["message"]` while message notifications
/// can show (`WakeNotifier.canShowMessageWakes()`), never `ring`. When `wakes` would be empty it
/// sends `push-unregister "apns"` instead, if a registration exists.
///
/// **Rings.** The PushKit token is registered as `apns-voip` under the current key, once on each
/// authenticated connection, as the mediator may have dropped the row meanwhile and nothing tells
/// the app, and when the key or the token changed or the registration is 7 days old. The `apns`
/// one is not: the mediator takes 6 of them an hour, and 60 of the other. The mediator seals rings
/// under the key that registration carries, so the previous key is deleted only once it has moved
/// to the current one, and until then an `apns` registration carries the current key again instead
/// of a fresh one.
///
/// **Rings without notifications.** CallKit shows a ring whether or not notifications are allowed,
/// so the rings are registered at every level with push. While no message wake can show there is
/// no `apns` registration: the rings are registered alone, under a key of their own, and only once
/// the `apns` one is off the mediator, which takes `apns-voip` with it. After a logout nothing is
/// registered for rings until the next connection's sync.
///
/// **Its answer.** An ACK makes the key current, deletes the previous one unless rings may still
/// come under it, and records the day and the `wakes`; it clears pending-register unless a new
/// request came in while the frame was out.
/// `forbidden` (the token is registered under another account) and `invalid` unregister the
/// install, fetch the token again and register that, once per connection. APNs hands an install
/// the same token again more often than not: when the token it hands back is the refused one,
/// nothing more is sent and the registration stays owed, and until the next logout a refusal of
/// that token is not answered with another replacement, so a later connection sends its
/// registration once and leaves the install registered with APNs. `rate_limited`, and
/// `unavailable` with `retry_after_s`, leave the registration owed to a later connection.
/// `unavailable` without `retry_after_s` means a later push frame of the account decides:
/// the frame is not sent again and its key does not become current; what a later connection sends
/// is built from the intent as it stands then. Every other answer, no answer within the control
/// client's 10 s, a lost connection and a frame that was never written leave it owed to a later
/// connection too, its key never current. The registration is recorded as owed before its frame
/// goes out, so a process that dies waiting registers at the next connection.
///
/// **One push frame at a time.** A frame goes out only once the previous one is answered, and it
/// is built at send time from the intent: the level, the token and the computed `wakes`.
/// Pending-register and pending-unregister are never both set; the later action clears the other,
/// so a level that loses push and gets it back before an answer leaves only the latest to send.
///
/// **No push at the level** (`pushAllowanceChanged(to:)`, and any sync at Maximum):
/// `push-unregister "*"` now, or at the next connection that lists `push/1`, then the install is
/// unregistered from APNs and both device push keys are deleted, whatever the answer. APNs is
/// contacted only when the install may hold a token (`PushState.apnsContacted`, a token on record,
/// or `PushTokenClient.isRegistered()`), so withdrawing registers nothing.
///
/// **Logout** (`removeRegistration()`): `push-unregister "*"` while the socket is up, then the
/// same deletions and the push state, whether or not it was answered. It waits for the network at
/// most `logoutUnregisterWait` in all, nyx-android's bound: the token's deletion, which waits
/// behind a token fetch in flight, gets what the unregister left of it. So a sync stuck on a frame
/// or a token fetch cannot hold up the logout. When the token cannot be deleted, or not within
/// that wait, the state that replaces the account's records the deletion
/// as owed (`PushState.pendingLogoutCleanUp`): the next sync, which comes after the next PIN,
/// makes it before anything else, whatever the level says, and registers nothing until it went
/// through. That state is written before the unregister goes out, so an app killed in between does
/// not leave the next account a registration that counts as its own. A sync waits for a removal
/// that is running, which would take the next account's registration with it.
///
/// Every frame goes out through `PushControl` (the mediator's control client), which packs on an
/// open Navia only. Neither a token nor a device push key reaches a log line. Every call blocks on
/// the push state file and the Keychain, so none runs on the main actor's thread unless its
/// caller is there.
public final class PushRegistrar: PushRegistrationRepository {
  static let platformAPNs = "apns"
  static let platformAll = "*"
  static let platformAPNsVoip = "apns-voip"

  /// A registration this many days old is refreshed; the mediator purges after 30.
  static let refreshDays: Int64 = 7

  /// The mediator purges a registration this many days after its last frame.
  static let purgeDays: Int64 = 30

  /// At most this many push frames on one connection: an unregister a withdrawn level left owed, a
  /// registration, and the registration of the token that replaced a refused one.
  static let maxFramesPerSync = 4
  /// How long a logout waits for the network: for the frame in flight, its own unregister and a
  /// token fetch in flight, all together.
  static let logoutUnregisterWait = AppConstants.Mediator.controlReplyTimeout * 2

  /// The longest a raise of the level waits for the withdrawal of the ring dismiss, nyx-android's
  /// bound.
  static let raiseWithdrawWait = Duration.seconds(3)

  /// The refusals that say the token itself is the problem.
  private static let tokenRefusals: Set<NackCode> = [.forbidden, .invalid]

  private let control: any PushControl
  private let store: PushStateStore
  private let keys: DevicePushKeys
  private let tokens: PushTokens
  private let wakeNotifier: any WakeNotifier
  private let resumedSignal: PushResumedSignal
  private let today: @Sendable () -> Int64
  private let newID: @Sendable () -> String
  private let clock: any Clock<Duration>
  private let log: NyxLog

  /// Whether the privacy level lets Apple's push service wake the phone. The maximum level does
  /// not.
  private let pushAllowed: @Sendable () -> Bool?

  /// Whether the ring registration may say `dismiss: true`: the level positively Standard, which a
  /// raise under way is not.
  private let dismissAllowed: @Sendable () -> Bool

  /// The PushKit token, once PushKit has handed one over; registered as `apns-voip` with the
  /// `ring` wake beside the `apns` registration, under the same device push key
  /// (`docs/protocols/calls.md`).
  private let voipToken = OSAllocatedUnfairLock<String?>(initialState: nil)

  /// The last connection on which the mediator ACKed the `apns-voip` registration.
  private let voipConnection = OSAllocatedUnfairLock<Int?>(initialState: nil)

  /// Told when the mediator ACKed a withdrawal of every registration, so a socket kept open only
  /// to carry it can close.
  private let withdrawn: @Sendable () async -> Void

  /// One push frame at a time.
  private let sendLock = AsyncLock()

  /// Bumped by each logout, so a sync that waited behind one sends nothing afterwards.
  private let epoch = OSAllocatedUnfairLock(initialState: 0)

  /// The epoch of the newest sync that got past every logout before it: the rings are registered
  /// only while it is the current one.
  private let syncedEpoch = OSAllocatedUnfairLock(initialState: 0)

  /// The last logout's removal, which outlives its caller.
  private let removal = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)

  /// The syncs the level change launched and that have not ended, by the order they were launched.
  private let launched = OSAllocatedUnfairLock(
    initialState: (next: 0, tasks: [Int: Task<Void, Never>]()))

  /// How many syncs have read the epoch they run in.
  private let syncsStarted = OSAllocatedUnfairLock(initialState: 0)

  /// The token APNs handed back unchanged when it replaced a refused one, with the epoch of that
  /// refusal: until a logout, a refusal of that token is not answered with another replacement.
  private let unchangedRefusal = OSAllocatedUnfairLock<(epoch: Int, token: String)?>(
    initialState: nil)

  /// The registrar of the app: frames through `control`, the push state `store`, the device push
  /// keys `keys`, the token through `tokens`, wakes as `wakeNotifier` can show them, and the level's
  /// push through `pushAllowed`, whether the ring registration may say `dismiss: true` through
  /// `dismissAllowed` (the level positively Standard), and `withdrawn` told once a withdrawal is
  /// ACKed.
  public convenience init(
    control: any PushControl,
    store: PushStateStore,
    keys: DevicePushKeys,
    tokens: PushTokens,
    wakeNotifier: any WakeNotifier,
    pushAllowed: @escaping @Sendable () -> Bool?,
    dismissAllowed: @escaping @Sendable () -> Bool,
    withdrawn: @escaping @Sendable () async -> Void = {}
  ) {
    let wall = SystemClock()
    self.init(
      control: control, store: store, keys: keys, tokens: tokens,
      wakeNotifier: wakeNotifier, resumedSignal: PushResumedSignal(),
      today: { PushRegistrar.epochDay(millis: wall.currentTimeMillis) },
      newID: WireLimits.newID, clock: ContinuousClock(), log: NyxLog(.push),
      pushAllowed: pushAllowed, dismissAllowed: dismissAllowed, withdrawn: withdrawn)
  }

  init(
    control: any PushControl,
    store: PushStateStore,
    keys: DevicePushKeys,
    tokens: PushTokens,
    wakeNotifier: any WakeNotifier,
    resumedSignal: PushResumedSignal,
    today: @escaping @Sendable () -> Int64,
    newID: @escaping @Sendable () -> String,
    clock: any Clock<Duration>,
    log: NyxLog,
    pushAllowed: @escaping @Sendable () -> Bool?,
    dismissAllowed: @escaping @Sendable () -> Bool,
    withdrawn: @escaping @Sendable () async -> Void = {}
  ) {
    self.control = control
    self.store = store
    self.keys = keys
    self.tokens = tokens
    self.wakeNotifier = wakeNotifier
    self.resumedSignal = resumedSignal
    self.today = today
    self.newID = newID
    self.clock = clock
    self.log = log
    self.pushAllowed = pushAllowed
    self.dismissAllowed = dismissAllowed
    self.withdrawn = withdrawn
  }

  /// The epoch day of `millis` since 1970, as Kotlin's `TimeUnit.MILLISECONDS.toDays` gives it:
  /// rounded toward zero.
  static func epochDay(millis: Int64) -> Int64 {
    millis / 86_400_000
  }

  /// What one push frame says.
  private enum Frame {
    case register(Set<PushWakeType>)
    case unregister(platform: String)
  }

  public func syncOnConnection() async throws {
    // Read before the wait: a logout that comes during it drops the account of this sync
    let started = epoch.withLock { $0 }
    await removal.withLock { $0 }?.value
    try Task.checkCancellation()
    syncedEpoch.withLock { $0 = max($0, started) }
    syncsStarted.withLock { $0 += 1 }
    do {
      guard try await finishLogoutCleanUp() else { return }
      try await sendLock.withLock { try await sendOwedFrames(started: started) }
      try await cleanUpWithoutPush()
      await syncVoip()
    } catch let cancellation as CancellationError {
      throw cancellation
    } catch {
      // The type only: an error can carry what it was given.
      log.warning("Push registration not brought up to date: \(errorTypeName(error))")
    }
  }

  /// Takes the PushKit token and registers it, when the level allows push. A registration the
  /// mediator refuses is dropped silently: rings then come over the foreground socket only.
  public func setVoipToken(_ token: String?) async {
    voipToken.withLock { $0 = token }
    await syncVoip()
  }

  private func syncVoip() async {
    guard control.listsApns(), pushAllowed() == true, let token = voipToken.withLock({ $0 })
    else { return }
    do {
      try await sendLock.withLock {
        let messagesShow = await !computedWakes().isEmpty
        // The level, the account and the key are read here: a withdrawal or a logout may have run
        // while this waited.
        let state = store.read()
        let connection = control.connectionID()
        // With messages the rings follow the `apns` registration; without, its unregister, which
        // would take them with it.
        guard pushAllowed() == true, !state.pendingUnregister, !state.pendingLogoutCleanUp,
          syncedEpoch.withLock({ $0 }) == epoch.withLock({ $0 }),
          messagesShow ? state.registeredDay != nil : state.registeredWakes.isEmpty
        else { return }
        let slot = state.currentKey ?? state.voip?.key ?? .a
        let dismiss = dismissAllowed()
        guard
          state.voip?.key != slot || state.voip?.token != token || isStale(state.voip?.day)
            || voipConnection.withLock({ $0 }) != connection || state.dismissHeld != dismiss
        else { return }
        // A key of their own while there is no `apns` registration to share one with
        var found = keys.existing(in: slot)
        if found == nil, state.currentKey == nil { found = try keys.create(in: slot) }
        guard let key = found else { return }
        _ = try await registerVoip(token: token, slot: slot, key: key, dismiss: dismiss)
      }
    } catch {
      log.warning("VoIP push registration not sent: \(errorTypeName(error))")
    }
  }

  /// Sends one `push-register` for `apns-voip` and records its ACK. `dismiss` is said when true, or
  /// when the mediator may still hold an earlier `true`; it counts as held from before the frame
  /// goes out until a `false` is ACKed.
  private func registerVoip(
    token: String, slot: DevicePushKeySlot, key: SymmetricKey, dismiss: Bool
  ) async throws -> ControlResult {
    let connection = control.connectionID()
    var held = false
    // Without an answer the mediator may hold it all the same
    try store.update { state in
      var next = state
      held = state.dismissHeld
      if state.voip?.key == nil { next.voip = VoipRegistration(key: slot, day: today()) }
      if dismiss { next.dismissHeld = true }
      return next
    }
    var body = Self.platform(Self.platformAPNsVoip)
    body.put("token", token)
    body.put("push_key", key.withUnsafeBytes { Base64Url.encode($0) })
    body.put("wakes", JSONArray(["ring"]))
    if dismiss || held { body.put("dismiss", dismiss) }
    let result = try await control.send(
      MediatorPlaintext.typePushRegister, members: body, id: newID())
    guard result == .acked else {
      log.warning("VoIP push registration not acknowledged")
      return result
    }
    voipConnection.withLock { $0 = connection }
    let registered = try store.update { state in
      guard !state.pendingLogoutCleanUp, (state.currentKey ?? slot) == slot else {
        return state
      }
      var next = state
      next.voip = VoipRegistration(key: slot, token: token, day: today())
      next.dismissHeld = dismiss
      return next
    }
    // The other slot may hold the key of an `apns` registration that was not answered
    if registered.currentKey == slot, !registered.pendingRegister {
      try keys.delete(slot.other)
    }
    return result
  }

  /// Takes `dismiss: true` back before the level is raised. It waits for the answer
  /// `raiseWithdrawWait` at most, and not at all on a connection that lists no push; what was not
  /// ACKed stays held, so the next sync sends it.
  public func withdrawRingDismiss() async {
    guard control.listsPush() else { return }
    let waited = clock.deadline(after: Self.raiseWithdrawWait)
    await withTaskGroup(of: Void.self) { group in
      group.addTask { [self] in
        do {
          try await sendLock.withLock { try await withdrawHeldDismiss() }
        } catch {
          log.warning("Ring dismiss not withdrawn: \(errorTypeName(error))")
        }
      }
      group.addTask { await waited() }
      await group.next()
      group.cancelAll()
    }
  }

  /// Registers the rings again without the dismiss, with the token on record, so APNs is asked for
  /// none. The registration is taken off only where the mediator refuses the frame or the token;
  /// every other failure leaves the withdrawal held.
  private func withdrawHeldDismiss() async throws {
    let state = store.read()
    guard state.dismissHeld, control.listsPush(), !state.pendingUnregister,
      !state.pendingLogoutCleanUp,
      let token = state.voip?.token ?? voipToken.withLock({ $0 }), let slot = state.voip?.key,
      let key = keys.existing(in: slot)
    else { return }
    let result = try await registerVoip(token: token, slot: slot, key: key, dismiss: false)
    if case .nacked(let code, _) = result, Self.tokenRefusals.contains(code) {
      _ = try await unregister(Self.platformAll)
    }
  }

  public var resumed: AsyncStream<Void> { resumedSignal.resumed }

  /// Moving to a level with push also signals `resumed`, once the state is written, so an
  /// authenticated connection's re-advertise pass runs once more.
  public func pushAllowanceChanged(to allowed: Bool) async throws {
    try store.update { state in
      if allowed { return state.requestingRegister() }
      var next = state
      next.pendingRegister = false
      next.pendingUnregister = true
      return next
    }
    log.info("Push \(allowed ? "allowed" : "withdrawn") by the privacy level")
    if allowed { resumedSignal.signalResumed() }
    launchSync()
  }

  public func removeRegistration() async {
    epoch.withLock { $0 += 1 }
    // Run to the end whatever happens to the caller, as Android's `NonCancellable` does.
    let task = removal.withLock { removal in
      let task = Task { [last = removal] in
        await last?.value
        await removeRegistrationToTheEnd()
      }
      removal = task
      return task
    }
    await task.value
  }

  // MARK: - Logout

  private func removeRegistrationToTheEnd() async {
    // APNs is counted as contacted only when it may have been: the token's deletion reads it
    _ = try? store.update { state in
      PushState(
        apnsContacted: state.apnsContacted || state.token != nil, pendingLogoutCleanUp: true)
    }
    // One wait for the whole removal, so the logout does not wait for the network twice
    let waited = clock.deadline(after: Self.logoutUnregisterWait)
    let answered = await withTaskGroup(of: Bool.self) { group in
      group.addTask { [self] in
        try? await sendLock.withLock {
          guard control.listsPush() else { return }
          let result = try await control.send(
            MediatorPlaintext.typePushUnregister, members: Self.platform(Self.platformAll),
            id: newID())
          log.info("Push unregister at logout: \(result)")
        }
        return true
      }
      group.addTask {
        await waited()
        return false
      }
      let first = await group.next() ?? false
      group.cancelAll()
      return first
    }
    if !answered { log.warning("Push unregister at logout not answered in time") }
    let tokenCleared = await deleteTokenAndKeysAtLogout(until: waited)
    do {
      // A token left registered keeps waking this install for the account that logged out, so
      // its deletion stays owed (PushState.pendingLogoutCleanUp).
      if tokenCleared {
        try store.clear()
      } else {
        try store.update { _ in PushState.loggedOutCleanUpOwed }
      }
    } catch {
      log.warning("Push state not cleared at logout: \(errorTypeName(error))")
    }
  }

  /// `deleteTokenAndKeys()` with the token's deletion given what is left of the logout's wait. A
  /// deletion still waiting when `waited` returns, as behind a token fetch APNs does not answer,
  /// stops waiting and is reported as not made, so the logout ends and the deletion stays owed; one
  /// that nothing holds up is made however little is left, since a cancelled task still takes a
  /// free lock. Both device push keys are deleted either way.
  private func deleteTokenAndKeysAtLogout(until waited: @escaping @Sendable () async -> Void)
    async -> Bool
  {
    let (cleared, timedOut) = await withTaskGroup(of: Bool?.self) { group in
      // A cancellation here is the timer's, which stopped the wait for the lock.
      group.addTask { [self] in (try? await deleteToken()) ?? false }
      group.addTask {
        await waited()
        return nil
      }
      // Whichever ends first stops the other: the deletion its timer, the timer the deletion's
      // wait for the lock. Nil is the timer's, and means the wait ran out only while the deletion
      // has no answer yet.
      var cleared: Bool?
      var timedOut = false
      while let result = await group.next() {
        group.cancelAll()
        if let result { cleared = result } else { timedOut = cleared == nil }
      }
      return (cleared ?? false, timedOut)
    }
    if timedOut && !cleared { log.warning("APNs token not deleted at logout in time") }
    deleteKeys()
    return cleared
  }

  // MARK: - The sync

  /// Deletes the token that a logout could not (`PushState.pendingLogoutCleanUp`), and both device
  /// push keys with it. True when nothing is owed, or nothing is any more; false while the
  /// deletion still fails, and the caller then registers nothing.
  ///
  /// - Throws: `CancellationError` when the calling task is cancelled before the deletion went
  ///   through, which then stays owed; what the push state throws.
  private func finishLogoutCleanUp() async throws -> Bool {
    guard store.read().pendingLogoutCleanUp else { return true }
    guard try await deleteTokenAndKeys() else { return false }
    try store.update { state in
      var next = state
      next.pendingLogoutCleanUp = false
      return next
    }
    log.info("APNs token left by the last logout deleted")
    return true
  }

  /// Sends what the intent owes the mediator, one frame after the other, until nothing is owed, a
  /// frame is not ACKed, or a logout came after `started`, the epoch the sync began in.
  private func sendOwedFrames(started: Int) async throws {
    var tokenReplaced = false
    for _ in 0..<Self.maxFramesPerSync {
      if epoch.withLock({ $0 }) != started { return }
      guard let frame = await nextFrame(store.read()) else { return }
      let proceed: Bool
      switch frame {
      case .register(let wakes):
        // Nil: the level lost push while the token was fetched; the intent is read again.
        guard let attempt = try await register(wakes, started: started) else { continue }
        if case .nacked(let code, _) = attempt.result, Self.tokenRefusals.contains(code),
          !tokenReplaced
        {
          tokenReplaced = true
          proceed = try await replaceRefused(attempt.token, code: code, started: started)
        } else {
          proceed = attempt.result == .acked
        }
      case .unregister(let platform):
        proceed = try await unregister(platform)
      }
      if !proceed { return }
    }
  }

  /// The frame the intent owes the mediator on the current connection, or nil for none.
  private func nextFrame(_ state: PushState) async -> Frame? {
    guard control.listsPush() else { return nil }
    // A level not read yet decides nothing: no unregister, no register.
    guard let allowed = pushAllowed() else { return nil }
    // The maximum level has no push: a registration still held there, because the level moved
    // before the unregister was written, is taken off. An unanswered frame is sent again on the
    // next connection.
    let isHeld =
      state.registeredDay != nil || !state.registeredWakes.isEmpty || state.voip != nil
    if state.pendingUnregister || (!allowed && isHeld) {
      return .unregister(platform: Self.platformAll)
    }
    guard allowed, control.listsApns() else { return nil }
    let wakes = await computedWakes()
    // Only the messages go: the rings are registered after it (`syncVoip()`).
    if wakes.isEmpty {
      return state.registeredWakes.isEmpty ? nil : .unregister(platform: Self.platformAPNs)
    }
    let due =
      state.pendingRegister || state.currentKey == nil || state.registeredWakes != wakes
      || isStale(state.registeredDay)
    return due ? .register(wakes) : nil
  }

  /// Whether a registration of `registeredDay` is due its refresh: none, `refreshDays` old or
  /// more, or of a day after today. A day so late that the refresh day overflows counts as stale,
  /// as Kotlin's wrapped range is empty.
  private func isStale(_ registeredDay: Int64?) -> Bool {
    guard let registeredDay else { return true }
    let (refreshDay, overflow) = registeredDay.addingReportingOverflow(Self.refreshDays)
    if overflow { return true }
    return !(registeredDay..<refreshDay).contains(today())
  }

  /// Answers a `forbidden` or `invalid` registration of `refused` in the epoch `started`:
  /// replaces the token, and returns true when the replacement differs, so it is registered on
  /// the same connection. When APNs hands back the refused token it returns false, since another
  /// frame would be refused too, and records the token, so a later refusal of it in the same
  /// epoch returns false without another replacement: replacing it would only unregister and
  /// register the install with APNs again.
  private func replaceRefused(_ refused: String, code: NackCode, started: Int) async throws
    -> Bool
  {
    let handedBackBefore = unchangedRefusal.withLock { recorded in
      guard let recorded, recorded.epoch == started else { return false }
      return Array(recorded.token.utf8) == Array(refused.utf8)
    }
    if handedBackBefore {
      log.warning(
        "Push registration refused (\(code.rawValue)); APNs has no other token, left for later")
      return false
    }
    log.warning("Push registration refused (\(code.rawValue)); registering a fresh token")
    let fresh = try await tokens.replaceToken()
    guard Array(fresh.utf8) != Array(refused.utf8) else {
      unchangedRefusal.withLock { $0 = (epoch: started, token: fresh) }
      log.warning("APNs handed back the refused token; registration left for later")
      return false
    }
    return true
  }

  /// `message` while a message wake can show; never `ring`, which needs calls.
  private func computedWakes() async -> Set<PushWakeType> {
    await wakeNotifier.canShowMessageWakes() ? [.message] : []
  }

  /// One `push-register` sent: the token it carried and its answer.
  private struct Attempt {
    let token: String
    let result: ControlResult
  }

  /// Sends one `push-register` for `wakes` and applies its answer, which it returns with the token
  /// it carried; nil when the level lost push, or a logout came after `started`, before the frame
  /// was built, which then sends nothing and makes no key. The registration is recorded as owed
  /// first; an ACK makes its key current, unless the level lost push while the frame was out.
  private func register(_ wakes: Set<PushWakeType>, started: Int) async throws -> Attempt? {
    let token = try await tokens.tokenForRegistration()
    guard pushAllowed() == true, epoch.withLock({ $0 }) == started else { return nil }
    let owed = try store.update { state in
      var next = state
      if !state.pendingUnregister { next.pendingRegister = true }
      return next
    }
    guard !owed.pendingUnregister else { return nil }
    // Never the slot the rings come under, whose key would be replaced
    let slot =
      owed.currentKey.map { holdsVoip(owed, under: $0.other) ? $0 : $0.other }
      ?? (holdsVoip(owed, under: .a) ? .b : .a)
    let members: JSONObject
    do {
      // CryptoKit wipes the key's bytes once this last copy is released.
      let kept = slot == owed.currentKey ? keys.existing(in: slot) : nil
      let key = try kept ?? keys.create(in: slot)
      var body = Self.platform(Self.platformAPNs)
      body.put("token", token)
      body.put("push_key", key.withUnsafeBytes { Base64Url.encode($0) })
      body.put("wakes", JSONArray(wakes.map(\.wire).sorted()))
      members = body
    }

    let result = try await control.send(
      MediatorPlaintext.typePushRegister, members: members, id: newID())
    Diag.event(.pushToken, (.provider, Diag.providerAPNs), (.ok, result == .acked ? 1 : 0))
    guard result == .acked else {
      log.warning("Push registration not acknowledged: \(result)")
      if pushAllowed() == false { try oweUnregister() }
      return Attempt(token: token, result: result)
    }
    var current = false
    let registered = try store.update { state in
      // The account of this registration logged out while the frame was out
      guard !state.pendingLogoutCleanUp else { return state }
      guard pushAllowed() != false else {
        // The mediator may now hold a row the level has no push for.
        var next = state
        next.pendingRegister = false
        next.pendingUnregister = true
        return next
      }
      current = true
      var next = state
      next.currentKey = slot
      next.registeredDay = today()
      next.registeredWakes = wakes
      next.pendingRegister =
        state.pendingRegister && state.registerRequests != owed.registerRequests
      return next
    }
    if current, !holdsVoip(registered, under: slot.other) { try keys.delete(slot.other) }
    log.info("Push registration acknowledged")
    return Attempt(token: token, result: result)
  }

  /// Whether the mediator may still seal rings under the key in `slot`.
  private func holdsVoip(_ state: PushState, under slot: DevicePushKeySlot) -> Bool {
    guard let voip = state.voip, voip.key == slot else { return false }
    return voip.day.map { today() - $0 < Self.purgeDays } ?? false
  }

  /// Records a withdrawal as owed: a register that was out when the level lost push may have been
  /// kept by the mediator.
  private func oweUnregister() throws {
    try store.update { state in
      var next = state
      next.pendingRegister = false
      next.pendingUnregister = true
      return next
    }
  }

  /// Sends one `push-unregister` for `platform`, `apns` or `*`; true when it was ACKed. Either
  /// takes the rings' registration off too, and both keys go: after `apns` the rings are
  /// registered again, under a new one.
  ///
  /// The mediator may carry it out and its answer get lost, so the registration counts as due
  /// before the frame goes out.
  private func unregister(_ platform: String) async throws -> Bool {
    try store.update { state in
      var next = state
      next.registeredDay = nil
      return next
    }
    let result = try await control.send(
      MediatorPlaintext.typePushUnregister, members: Self.platform(platform), id: newID())
    guard result == .acked else {
      log.warning("Push unregister not acknowledged: \(result)")
      return false
    }
    try store.update { state in
      var next = state
      if Array(platform.utf8) == Array(Self.platformAll.utf8) { next.pendingUnregister = false }
      next.voip = nil
      next.registeredDay = nil
      next.registeredWakes = []
      next.currentKey = nil
      next.dismissHeld = false
      return next
    }
    try keys.deleteAll()
    log.info("Push unregister acknowledged")
    if Array(platform.utf8) == Array(Self.platformAll.utf8) {
      // Apart from this sync: the socket's closing ends the syncs that run on it.
      Task { [withdrawn] in await withdrawn() }
    }
    return true
  }

  /// Where the level has no push, deletes what APNs and the Keychain still hold of it.
  ///
  /// - Throws: `CancellationError` when the calling task is cancelled before the token's deletion
  ///   went through.
  private func cleanUpWithoutPush() async throws {
    guard pushAllowed() == false else { return }
    _ = try await deleteTokenAndKeys()
  }

  /// Unregisters the install from APNs when it may hold a token, and deletes both device push
  /// keys. True when APNs holds nothing of this install any more; false when its deletion failed.
  ///
  /// - Throws: `CancellationError` only, when the calling task is cancelled before the token's
  ///   deletion went through, as while it waits for a token fetch to end; the keys are then left
  ///   as they are, as on Android.
  private func deleteTokenAndKeys() async throws -> Bool {
    let tokenCleared = try await deleteToken()
    deleteKeys()
    return tokenCleared
  }

  /// Unregisters the install from APNs when it may hold a token: true when APNs holds nothing of
  /// this install any more; false when its deletion failed.
  ///
  /// - Throws: `CancellationError` only, when the calling task is cancelled first.
  private func deleteToken() async throws -> Bool {
    do {
      try await tokens.deleteAll()
      return true
    } catch let cancellation as CancellationError {
      throw cancellation
    } catch {
      log.warning("APNs token not deleted; trying again later: \(errorTypeName(error))")
      return false
    }
  }

  /// Deletes both device push keys. Never throws.
  private func deleteKeys() {
    do {
      try keys.deleteAll()
    } catch {
      log.warning("Device push keys not deleted: \(errorTypeName(error))")
    }
  }

  /// The body `{"platform": platform}`.
  private static func platform(_ platform: String) -> JSONObject {
    var members = JSONObject()
    members.put("platform", platform)
    return members
  }

  // MARK: - The level's syncs

  /// Runs `syncOnConnection()` on its own, as Android launches it on the app's socket scope.
  private func launchSync() {
    launched.withLock { launched in
      let id = launched.next
      launched.next += 1
      launched.tasks[id] = Task { [self] in
        try? await syncOnConnection()
        _ = self.launched.withLock { $0.tasks.removeValue(forKey: id) }
      }
    }
  }

  /// Returns once every sync the level change launched has ended, those launched meanwhile included:
  /// Android's `advanceUntilIdle()` over the app scope, for the tests.
  func waitForLaunchedSyncs() async {
    while let task = launched.withLock({ $0.tasks.min { $0.key < $1.key }?.value }) {
      await task.value
    }
  }

  /// How many syncs have read the epoch they run in, for the tests that start a logout behind
  /// one.
  var startedSyncCount: Int { syncsStarted.withLock { $0 } }

  /// How many logouts have begun, for the tests that answer a frame once one has.
  var currentEpoch: Int { epoch.withLock { $0 } }
}

extension Clock where Duration == Swift.Duration {
  /// Returns, when called, once `wait` from now has passed on this clock: at once after that, and
  /// at once when the calling task is cancelled.
  fileprivate func deadline(after wait: Duration) -> @Sendable () async -> Void {
    let end = now.advanced(by: wait)
    return { try? await sleep(until: end, tolerance: nil) }
  }
}
