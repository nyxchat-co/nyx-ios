import CryptoKit
import Darwin
import Foundation
import NyxDomain
import NyxFoundation
import NyxL10n
import Security
import notify

/// What a wake's alert shows, as `PushWakeHandler` decides it.
public enum WakeAlert: Sendable, Hashable {
  /// Not a wake this app reads: the alert is delivered as the mediator sent it.
  case asSent

  /// The texts of these kinds, in the order of `NotificationKind.allCases`; never empty.
  /// `unrecorded` are those of them the push state does not hold, since the wake that showed them
  /// wrote nothing: the app's clearing cannot take them off the next alert, which keeps them.
  case kinds([NotificationKind], unrecorded: Set<NotificationKind> = [])

  /// The neutral "New message" alone, recorded in the push state.
  public static let neutral = WakeAlert.kinds([.message])

  /// The neutral "New message" alone, of a wake that wrote nothing.
  public static let neutralUnrecorded = WakeAlert.kinds([.message], unrecorded: [.message])
}

/// What the notification service extension does with a push (`docs/protocols/push.md`, "The push",
/// the push protocol, R1, R3, R5): the port of nyx-android's `PushWakeHandler`. A wake shows the
/// text of each kind it carries, or the neutral "New message":
/// - a version 1 wake that opens under the current device push key, or else the pending one, and
///   whose kinds the app reads, shows the text of each kind, duplicates included;
/// - one that opens but whose format or kinds the app does not read shows the neutral "New
///   message";
/// - one that opens under neither key, or whose `p` is damaged, shows "New message" and sets
///   pending-register, so the next authenticated connection registers a fresh key;
/// - any wake while the registration is being withdrawn (`PushState.pendingUnregister`), any wake
///   while the last logout's clean-up is
///   owed (`PushState.pendingLogoutCleanUp`), which makes it the logged-out account's, and any
///   wake at an install that holds no token, no registration and no device push key
///   (`PushState.holdsInstall`), which makes it an erased install's, show the neutral "New
///   message" and write nothing: an APNs alert always shows, where Android posts nothing (plan
///   R8);
/// - a push that is not a version 1 wake is delivered as it was sent, and writes nothing.
///
/// A wake that cancels a ring (`WakePayload.cancel(of:)`) shows "Missed call" beside the kinds it
/// carries, or "Call ended" when the app already ended that ring itself
/// (`PushState.finishedRings`), and then only when it carries no other new kind. It records the
/// ring in `PushState.cancelledRings` and posts `ringCancelled` to the running app, which ends the
/// ring that still rings.
///
/// Every wake alert carries the collapse id `m`, so each one replaces the alert before it (plan
/// O3). The new alert shows the new wake's kinds together with those of the alert on screen that
/// still show, and records them in `PushState.kindsShown`. A kind on screen still shows while the
/// state holds it, since the app takes a kind out when the user opens the list that shows it, and
/// when the wake that showed it wrote nothing, so the state never held it (`WakeAlert.kinds`'s
/// `unrecorded`). A kind the state holds that the alert on screen does not show, one swiped away
/// or never shown, does not come back. Recording these kinds, besides pending-register, is the one
/// state a wake writes.
///
/// It never dials, never reaches the socket, never writes the database and opens no Navia or
/// database key: it is built from the push state and the device push keys alone, none of which
/// the KeyGate guards, so the extension derives nothing (`NSEKeyFreeTests`). Neither a payload nor
/// a token reaches a log line. Every call blocks on the Keychain and the push state file; none
/// throws.
public struct PushWakeHandler: Sendable {
  private static let log = NyxLog(.push)

  /// The Darwin notification the extension posts once it recorded a cancelled ring. It carries
  /// nothing: the app reads `PushState.cancelledRings`.
  public static let ringCancelled = "\(Localizer.appGroup).ringCancelled"

  private let store: PushStateStore
  private let keys: DevicePushKeys

  public init(store: PushStateStore, keys: DevicePushKeys) {
    self.store = store
    self.keys = keys
  }

  /// The handler of the notification service extension: the push state of the app group, and the
  /// device push keys in the shared Keychain group `bundle`'s Info.plist names. Nil when the
  /// process has no app group container; with no access group named, no key opens a wake.
  public static func appGroup(bundle: Bundle = .main) -> PushWakeHandler? {
    guard let store = PushStateStore.appGroup() else { return nil }
    let keyStore: any PushKeyStore =
      PushKeyKeychain(bundle: bundle) ?? UnavailablePushKeyStore()
    return PushWakeHandler(store: store, keys: DevicePushKeys(store: keyStore))
  }

  /// What the alert of a push shows, the push's custom keys as `data` (`WakePayload.data(of:)`).
  /// `onScreen` is the wake alert this extension delivered that still shows, as
  /// `WakeContent.alert(of:)` reads it, or nil.
  public func onMessage(
    _ data: [String: String], onScreen: WakeAlert?, now: Date = Date()
  ) -> WakeAlert {
    let envelope = WakePayload.envelope(of: data)
    if case .notAWake = envelope { return .asSent }
    let state = store.read()
    guard state.showsWakes else {
      return Self.unrecorded([.message], onScreen: onScreen, state: state)
    }

    let kinds: [NotificationKind]
    let registerOwed: Bool
    var cancel: WakePayload.Cancel?
    if case .sealed(let sealed) = envelope,
      var plaintext = keys.open(current: state.currentKey, sealed: sealed)
    {
      cancel = WakePayload.cancel(of: plaintext)
      kinds = WakePayload.kinds(of: plaintext) ?? [.message]
      registerOwed = false
      zero(&plaintext)
    } else {
      Self.log.info(
        "Wake opened under no device push key; registering again at the next connection")
      kinds = [.message]
      registerOwed = true
    }

    let nowMs = Int64(now.timeIntervalSince1970 * 1000)
    var ringToEnd = false
    do {
      let next = try store.update { current in
        // The level may have moved since the read; a state that shows no wakes stays as it is.
        guard current.showsWakes else { return current }
        var next = registerOwed ? current.requestingRegister() : current
        var shown = kinds
        if let cancel {
          let finished = current.finishedRings.contains { $0.id == cancel.id }
          shown = Self.shown(by: cancel, finished: finished)
          if !finished {
            next.cancelledRings = RingMark.adding(cancel.id, to: current.cancelledRings, now: nowMs)
            ringToEnd = true
          }
        }
        next.kindsShown = Self.stillShown(onScreen, stored: current.kindsShown).union(shown)
        return next
      }
      guard next.showsWakes else {
        return Self.unrecorded([.message], onScreen: onScreen, state: next)
      }
      if ringToEnd { notify_post(Self.ringCancelled) }
      return .kinds(WakeTexts.ordered(next.kindsShown))
    } catch {
      // The alert goes ahead when the state cannot be written. The case only: the error names
      // nothing more.
      Self.log.warning("Wake state not recorded: \(caseName(of: error))")
      return Self.unrecorded(kinds, onScreen: onScreen, state: state)
    }
  }

  /// The kinds a cancel adds to the alert: the kinds woken with it, and "Missed call" for a ring
  /// still open, or "Call ended" for one the app ended, which only a cancel with nothing else
  /// to say shows.
  private static func shown(by cancel: WakePayload.Cancel, finished: Bool) -> [NotificationKind] {
    switch (finished, cancel.woken.isEmpty) {
    case (false, _): cancel.woken + [.missedCall]
    case (true, true): [.callEnded]
    case (true, false): cancel.woken
    }
  }

  /// The kinds of the alert `onScreen` that still show: those the push state `stored` holds, and
  /// those the wake that showed them did not record. A recorded one the state no longer holds was
  /// taken out by the app.
  private static func stillShown(
    _ onScreen: WakeAlert?, stored: Set<NotificationKind>
  ) -> Set<NotificationKind> {
    guard case .kinds(let kinds, let unrecorded) = onScreen else { return [] }
    // "Call ended" is quiet because it adds nothing new, so a later alert never carries it on.
    return Set(
      kinds.filter { $0 != .callEnded && (stored.contains($0) || unrecorded.contains($0)) })
  }

  /// The alert of a wake that writes nothing under `state`: `kinds` and those of the alert
  /// `onScreen` that still show, the ones `state` does not hold marked as unrecorded.
  private static func unrecorded(
    _ kinds: [NotificationKind], onScreen: WakeAlert?, state: PushState
  ) -> WakeAlert {
    let shown = stillShown(onScreen, stored: state.kindsShown).union(kinds)
    return .kinds(WakeTexts.ordered(shown), unrecorded: shown.subtracting(state.kindsShown))
  }

  /// How the alert of a wake presents itself under the push state `now`: quiet while every chat
  /// that can wake this phone is muted, and naming the one chat there is. Never throws.
  public func presentation(now: Date = Date()) -> WakePresentation {
    let state = store.read()
    return WakePresentation(
      quiet: Int64(now.timeIntervalSince1970 * 1000) < state.quietUntilMs, chat: state.soleChat)
  }

  /// What a VoIP push says (`docs/protocols/calls.md`, "Mediator control plane"), read under the
  /// device push key and nothing else: it touches no state, no database and no Navia key, so the
  /// PushKit callback can run it before it reports the call.
  public func ringVerdict(_ data: [String: String], now: Date = Date()) -> RingVerdict {
    guard case .sealed(let sealed) = WakePayload.envelope(of: data) else { return .unreadable }
    let state = store.read()
    guard !state.pendingLogoutCleanUp,
      var plaintext = keys.open(current: state.currentKey, sealed: sealed)
    else { return .unreadable }
    defer { zero(&plaintext) }
    guard let id = WakePayload.ringId(of: plaintext) else { return .notARing }
    let dismiss = WakePayload.dismissToken(of: plaintext)
    guard id != WakePayload.noRingId else { return .ring(id: nil, dismiss: dismiss) }
    let nowMs = Int64(now.timeIntervalSince1970 * 1000)
    let ended = (state.cancelledRings + state.finishedRings).filter {
      nowMs - $0.atMs < RingMark.keptMs
    }
    return ended.contains { $0.id == id } ? .cancelled : .ring(id: id, dismiss: dismiss)
  }

  /// The app ended the ring `id` itself: a cancel for it shows "Call ended", and the same VoIP
  /// push replayed rings nothing. Never throws.
  public func ringFinished(_ id: String, now: Date = Date()) {
    let nowMs = Int64(now.timeIntervalSince1970 * 1000)
    do {
      try store.update { state in
        var next = state
        next.finishedRings = RingMark.adding(id, to: state.finishedRings, now: nowMs)
        return next
      }
    } catch {
      Self.log.warning("Finished ring not recorded: \(caseName(of: error))")
    }
  }

  /// The rings a cancel wake ended in the last `withinMs`, oldest first.
  public func cancelledRings(withinMs: Int64, now: Date = Date()) -> [String] {
    let nowMs = Int64(now.timeIntervalSince1970 * 1000)
    return store.read().cancelledRings.filter { nowMs - $0.atMs < withinMs }.map(\.id)
  }

  /// APNs handed this install a new device `token`, as hex: recorded with a registration owed,
  /// unless the registration is being withdrawn. Never throws.
  public func onNewToken(_ token: String) {
    do {
      try store.update { state in
        guard !state.pendingUnregister,
          state.token.map({ Array($0.utf8) != Array(token.utf8) }) ?? true
        else {
          return state
        }
        var next = state
        next.token = token
        next.apnsContacted = true
        return next.requestingRegister()
      }
    } catch {
      Self.log.warning("New token not recorded: \(caseName(of: error))")
    }
  }

  /// The case of a store error, or the type's name for any other error.
  private func caseName(of error: any Error) -> String {
    (error as? PushStateStoreError)?.description ?? String(describing: type(of: error))
  }

  /// Overwrites this handler's copy of a wake's plaintext once its kinds are read, as Android
  /// zeroes its array. The copies CryptoKit makes inside its call are its own.
  private func zero(_ plaintext: inout Data) {
    plaintext.withUnsafeMutableBytes { bytes in
      guard let base = bytes.baseAddress else { return }
      _ = memset_s(base, bytes.count, 0, bytes.count)
    }
  }
}

/// The key store of an extension whose Info.plist names no shared access group: it holds no key,
/// and cannot be read, so every wake opens under neither slot.
struct UnavailablePushKeyStore: PushKeyStore {
  func importKey(_ key: SymmetricKey, at slot: DevicePushKeySlot) throws {
    throw PushKeyKeychainError.status(errSecMissingEntitlement)
  }

  func key(at slot: DevicePushKeySlot) throws -> SymmetricKey? {
    throw PushKeyKeychainError.status(errSecMissingEntitlement)
  }

  func deleteKey(at slot: DevicePushKeySlot) throws {
    throw PushKeyKeychainError.status(errSecMissingEntitlement)
  }
}

/// What a VoIP push turned out to be (`PushWakeHandler.ringVerdict(_:)`).
public enum RingVerdict: Sendable, Equatable {
  /// It opened under a device push key and says `call`, for the ring `id`, nil when the sender
  /// put none there, with what dismisses it, nil when the wake carried no secret.
  case ring(id: String?, dismiss: DismissToken? = nil)
  /// It says `call` for a ring a cancel wake or the app already ended.
  case cancelled
  /// It opened and says something else.
  case notARing
  /// It is damaged, opens under no key, or is for an account that logged out.
  case unreadable
}
