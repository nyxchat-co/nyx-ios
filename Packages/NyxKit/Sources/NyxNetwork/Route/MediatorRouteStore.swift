import Foundation
import NyxDomain
import NyxFoundation
import os

/// The way the main account's traffic goes to the mediator.
public enum MediatorRoute: Sendable, Equatable {
  /// The pinned clearnet host: today's route.
  case clearnet

  /// The mediator's onion service through Tor, "Use Tor for all chats"
  /// (`docs/protocols/whistles.md`, "Transport: one socket over Tor per whistle").
  case onion
}

/// The person's `PrivacyLevel`, from which the route of the main account follows, kept in the
/// encrypted preferences under `keyPrivacyLevel`, and whether this account has authenticated over
/// the onion route before (`keyOnionEstablished`).
///
/// Both are read when the store is made and moved by every write, so a request asks `isTor` at
/// once, from any thread, with no Keychain read on its path once the choice is known. Until a
/// choice is stored the level reads as `.maximum` and `isLevelChosen` is false: onboarding asks
/// the person (`chooseInitialLevel(_:)`), and the socket and Tor wait for the answer.
///
/// **Fails closed.** A stored value that is no level (a text this build does not know) reads as
/// `.maximum`, for the rest of the process: the route never falls back to the clearnet because a
/// file could not be understood. Only `setLevel(_:)` with a lower level moves it down, and the only
/// caller of that is the person's own action (`MediatorRouteController`).
///
/// A value the Keychain will not hand over yet is not a choice. The process can start with the
/// phone locked (a background task), when the Keychain refuses every read; the level reads as
/// `.maximum` meanwhile, and `isTor` and `observeTorForAll()` read again until one read answers, so
/// the first ask after the unlock gets the person's own choice.
///
/// `onionEstablished` picks the proof of work of an onion AUTH: the cheap one once the mediator has
/// accepted this account over the onion route, the dearer one before that or after it said
/// `pow_required`. An unreadable value reads as not established.
public final class MediatorRouteStore: Sendable, MaximumAnonymityRepository, PrivacyLevelHolder {
  /// The preferences key of the level.
  public static let keyPrivacyLevel = "privacy_level"

  /// The preferences key of the level left through the offer of Standard, by its name alone; empty
  /// once a change of the level forgot it.
  public static let keyReturnLevel = "privacy_level_return"

  /// The preferences key of the mark that the onion route accepted this account.
  public static let keyOnionEstablished = "main_onion_established"

  private static let on = "true"
  private static let off = "false"

  private struct State {
    var established: Bool
    /// What the Keychain holds of `established`, as far as this process knows.
    var stored: Bool
    /// The choice is known: it was read, or written by this process.
    var resolved: Bool
    /// A level is stored, or was chosen in this process.
    var chosen: Bool
    /// What is stored names no level this build knows, so the Maximum it reads as is a guess.
    var guessed: Bool
    /// The last raising of the level could not be written, so it holds in memory but a restart
    /// would read the old one.
    var unwritten = false
    /// A raise of the level is under way, which starts before the level moves.
    var raisePending = false
    /// The requests that only Standard allows, still under way (`whileDirect`).
    var directSends: [Int: Task<Void, Never>] = [:]
    var lastDirectSend = 0
  }

  private let preferences: any AutoDownloadPreferences
  private let log: NyxLog
  private let level: StateBroadcast<PrivacyLevel>
  private let torForAll: StateBroadcast<Bool>
  private let maximum: StateBroadcast<Bool>
  private let state: OSAllocatedUnfairLock<State>
  private let pushMirror: (any PushAllowedMirror)?
  /// Whether the level lets Apple's push service wake the phone; nil while the level is not read
  /// and no mirror is left, which is no decision.
  private let pushDecision: StateBroadcast<Bool?>

  public init(
    preferences: any AutoDownloadPreferences, pushMirror: (any PushAllowedMirror)? = nil,
    log: NyxLog = NyxLog(.whistles)
  ) {
    self.preferences = preferences
    self.pushMirror = pushMirror
    self.log = log
    let stored = Self.readLevel(preferences, log: log)
    let established = Self.readEstablished(preferences)
    let initial = stored?.level ?? .maximum
    level = StateBroadcast(initial)
    torForAll = StateBroadcast(initial.torForAll)
    maximum = StateBroadcast(initial.maxAnonymity)
    if let stored {
      pushDecision = StateBroadcast(stored.level.pushAllowed)
      pushMirror?.save(stored.level.pushAllowed)
      pushMirror?.saveDirect(stored.chosen && stored.level == .standard)
    } else {
      pushDecision = StateBroadcast(pushMirror?.current())
    }
    state = OSAllocatedUnfairLock(
      initialState: State(
        established: established, stored: established,
        resolved: stored != nil, chosen: stored?.chosen ?? false,
        guessed: stored?.guessed ?? false))
  }

  /// The level in force now.
  public var privacyLevel: PrivacyLevel {
    resolve()
    return level.value
  }

  /// `privacyLevel`, the current value first and then each change.
  public func observePrivacyLevel() -> AsyncStream<PrivacyLevel> {
    resolve()
    return level.stream()
  }

  /// Whether the level allows push, or nil while the Keychain has not handed the level over and no
  /// mirror of the last known answer exists. A caller that starts or stops a push registration
  /// leaves it alone on nil: the Maximum that an unread level reads as is not a decision.
  public var knownPushAllowed: Bool? {
    resolve()
    return pushDecision.value
  }

  /// `knownPushAllowed`, the current value first and then each change; nil is skipped by the
  /// caller.
  public func observePushAllowed() -> AsyncStream<Bool?> {
    resolve()
    return pushDecision.stream()
  }

  /// An erase stopped the pushes: nothing is decided on them until a level is chosen or a session
  /// opens (`decidePush()`).
  public func withdrawPushDecision() { pushDecision.set(nil) }

  /// A session opened: the level decides on the pushes again, once it is read.
  public func decidePush() {
    resolve()
    if state.withLock({ $0.resolved }) { pushDecision.set(level.value.pushAllowed) }
  }

  /// Whether the level is positively Standard: chosen, read or written by this process, and not
  /// about to be raised. While the Keychain does not hand the level over, the mirror of the last
  /// such answer says it. Only this lets a Decline be told to the mediator.
  public var knownDirect: Bool {
    resolve()
    let (pending, resolved) = state.withLock { ($0.raisePending, $0.resolved) }
    if pending { return false }
    return resolved ? isStandardChosen : pushMirror?.isDirect() == true
  }

  /// A raise of the level starts (`true`) or is over, done or not. From the start until then the
  /// level is not Standard for `knownDirect`, in this process and in one started meanwhile.
  public func setRaisePending(_ pending: Bool) {
    let (resolved, sends) = state.withLock {
      $0.raisePending = pending
      return ($0.resolved, pending ? Array($0.directSends.values) : [])
    }
    for send in sends { send.cancel() }
    if pending {
      pushMirror?.saveDirect(false)
    } else if resolved {
      pushMirror?.saveDirect(isStandardChosen)
    }
  }

  /// Runs `send`, a request that only Standard allows: not at all unless `knownDirect` holds, and
  /// cancelled by a raise that starts while it is under way.
  public func whileDirect(_ send: @escaping @Sendable () async -> Void) async {
    guard knownDirect else { return }
    let started: (id: Int, task: Task<Void, Never>)? = state.withLock { state in
      guard !state.raisePending else { return nil }
      state.lastDirectSend += 1
      let task = Task { await send() }
      state.directSends[state.lastDirectSend] = task
      return (state.lastDirectSend, task)
    }
    guard let started else { return }
    await withTaskCancellationHandler {
      await started.task.value
    } onCancel: {
      started.task.cancel()
    }
    state.withLock { _ = $0.directSends.removeValue(forKey: started.id) }
  }

  private var isStandardChosen: Bool {
    level.value == .standard && state.withLock { $0.chosen }
  }

  /// Writes again a raise that could not be written. Whether the level in force is the stored one.
  public func storeRaise() -> Bool {
    guard state.withLock({ $0.unwritten }) else { return true }
    // Only a raise is left unwritten, and no level above Standard has a way back
    guard write([Self.keyPrivacyLevel: level.value.rawValue, Self.keyReturnLevel: ""]) else {
      return false
    }
    state.withLock { $0.unwritten = false }
    return true
  }

  /// Whether `privacyLevel` was read or set: not while the Keychain has not handed it over, nor
  /// while what it holds is a name this build does not know.
  public var isLevelKnown: Bool {
    resolve()
    return state.withLock { $0.resolved && !$0.guessed }
  }

  /// Whether the person, or a restored archive, has picked a level.
  public var isLevelChosen: Bool {
    resolve()
    return state.withLock { $0.chosen }
  }

  /// Whether the main account's traffic goes over Tor now.
  public var isTor: Bool { privacyLevel.torForAll }

  /// The route a dial or a transfer takes now.
  public var route: MediatorRoute { isTor ? .onion : .clearnet }

  /// `isTor`, the current value first and then each change.
  public func observeTorForAll() -> AsyncStream<Bool> {
    resolve()
    return torForAll.stream()
  }

  /// Whether each new contact gets a mailbox of its own now: the `.maximum` level.
  public var isOn: Bool { privacyLevel.maxAnonymity }

  /// `isOn`, the current value first and then each change.
  public func observe() -> AsyncStream<Bool> {
    resolve()
    return maximum.stream()
  }

  /// Whether the mediator accepted this account over the onion route and has not asked for the
  /// dearer proof since.
  public var onionEstablished: Bool { state.withLock { $0.established } }

  /// Stores the level. Raising it takes effect at once, whether or not the write reached the
  /// Keychain, since more privacy is the safe side; lowering it takes effect only once it is stored,
  /// so an unwritten lowering never leaves a phone on a level that the next start puts back up.
  ///
  /// A raise that was not written is written again with the next `setOnionEstablished(_:)`, which
  /// is what an onion AUTH that the mediator accepted calls.
  ///
  /// - Returns: whether the choice is stored.
  @discardableResult
  public func setLevel(_ new: PrivacyLevel) -> Bool {
    setLevel(new, leaving: nil)
  }

  /// `setLevel(_:)`, with `leaving` the level the person leaves through the offer of Standard: kept
  /// as the way back in the one write of the new level, so an app that dies leaves neither without
  /// the other. Any other change of the level forgets the way back in that same write.
  @discardableResult
  public func setLevel(_ new: PrivacyLevel, leaving: PrivacyLevel?) -> Bool {
    let raising = new > level.value
    var values = [Self.keyPrivacyLevel: new.rawValue]
    if let leaving {
      values[Self.keyReturnLevel] = leaving.rawValue
    } else if new != level.value {
      values[Self.keyReturnLevel] = ""
    }
    if raising {
      state.withLock {
        $0.resolved = true
        $0.chosen = true
        $0.guessed = false
      }
      publish(new)
    }
    let written = write(values)
    if raising {
      state.withLock { $0.unwritten = !written }
    } else if written {
      state.withLock {
        $0.resolved = true
        $0.chosen = true
        $0.guessed = false
        $0.unwritten = false
      }
      publish(new)
    }
    return written
  }

  /// Stores the first choice of a level, whatever the level reads as now: `setLevel(_:)` stores
  /// nothing new for the level that an unchosen account already reads as.
  ///
  /// - Returns: whether the choice is stored; nothing changes when it is not.
  @discardableResult
  public func chooseInitialLevel(_ new: PrivacyLevel) -> Bool {
    guard write([Self.keyPrivacyLevel: new.rawValue, Self.keyReturnLevel: ""]) else {
      return false
    }
    state.withLock {
      $0.resolved = true
      $0.chosen = true
      $0.guessed = false
      $0.unwritten = false
    }
    publish(new)
    return true
  }

  /// The level the person left through the offer of Standard, while the level is still Standard;
  /// nil when there is none or it cannot be read. Read from the preferences at every call and never
  /// when the store is made, so only what runs past the PIN reads it.
  public func returnLevel() -> PrivacyLevel? {
    guard level.value == .standard else { return nil }
    do {
      guard let stored = try preferences.getString(Self.keyReturnLevel),
        let left = PrivacyLevel(rawValue: stored), left.torForAll
      else { return nil }
      return left
    } catch {
      log.warning("The level to go back to cannot be read (\(errorTypeName(error)))")
      return nil
    }
  }

  /// Stores the level the person left through the offer of Standard. The next change of the level
  /// forgets it.
  public func rememberReturnLevel(_ left: PrivacyLevel) {
    write(Self.keyReturnLevel, left.rawValue)
  }

  /// Records that the mediator accepted (or, with `false`, asked again for the dearer proof of) an
  /// onion AUTH of this account.
  public func setOnionEstablished(_ value: Bool) {
    if markOnionEstablished(value) { persistOnionEstablished() }
  }

  /// Sets the mark in memory only, which is what the next AUTH reads, and says whether the
  /// Keychain has to be written (`persistOnionEstablished()`): the value changed, an earlier write
  /// did not land, or a turning on is still unwritten. For a caller that holds a lock a Keychain
  /// write must not run under.
  public func markOnionEstablished(_ value: Bool) -> Bool {
    state.withLock { state in
      state.established = value
      return state.established != state.stored || state.unwritten
    }
  }

  /// Writes the mark as it stands now, and a turning on that was not written.
  public func persistOnionEstablished() {
    let value = state.withLock { $0.established }
    if write(Self.keyOnionEstablished, value) { state.withLock { $0.stored = value } }
    // A raise that was not written is tried again here, over a connection that works
    _ = storeRaise()
  }

  /// The phone was wiped: the next account has chosen no level yet and has never been accepted
  /// over the onion route. What the Keychain held went with the erase, so nothing is read or
  /// written here.
  public func reset() {
    state.withLock {
      $0 = State(
        established: false, stored: false, resolved: true, chosen: false, guessed: false)
    }
    publish(.maximum)
  }

  /// Reads the choice again while it is not known.
  private func resolve() {
    guard !state.withLock({ $0.resolved }), let stored = Self.readLevel(preferences, log: log)
    else { return }
    let established = Self.readEstablished(preferences)
    let first = state.withLock { state in
      let first = !state.resolved
      if first, !state.established {
        state.established = established
        state.stored = established
      }
      state.resolved = true
      state.chosen = stored.chosen
      state.guessed = stored.guessed
      return first
    }
    if first { publish(stored.level) }
  }

  /// Moves the level and what is read from it, together.
  private func publish(_ new: PrivacyLevel) {
    level.set(new)
    torForAll.set(new.torForAll)
    maximum.set(new.maxAnonymity)
    // The mirror first: a phone that is locked when the process dies still reads this answer
    pushMirror?.save(new.pushAllowed)
    pushMirror?.saveDirect(isStandardChosen && !state.withLock { $0.raisePending })
    pushDecision.set(new.pushAllowed)
  }

  @discardableResult
  private func write(_ key: String, _ value: Bool) -> Bool {
    write(key, value ? Self.on : Self.off)
  }

  @discardableResult
  private func write(_ key: String, _ value: String) -> Bool {
    write([key: value])
  }

  private func write(_ values: [String: String]) -> Bool {
    do {
      try preferences.putStrings(values)
      return true
    } catch {
      log.warning("The route state was not stored: \(errorTypeName(error))")
      return false
    }
  }

  private static func readEstablished(_ preferences: any AutoDownloadPreferences) -> Bool {
    (try? preferences.getString(keyOnionEstablished)) == on
  }

  /// The stored level and whether one is stored, or nil when the Keychain does not hand it over.
  /// Nothing stored reads as an unchosen `.maximum`.
  private static func readLevel(_ preferences: any AutoDownloadPreferences, log: NyxLog)
    -> (level: PrivacyLevel, chosen: Bool, guessed: Bool)?
  {
    do {
      guard let stored = try preferences.getString(keyPrivacyLevel) else {
        return (.maximum, false, false)
      }
      guard let level = PrivacyLevel(rawValue: stored) else {
        log.warning("The privacy level is not one this build knows - Tor and mailboxes stay on")
        return (.maximum, true, true)
      }
      return (level, true, false)
    } catch {
      log.warning("The privacy level cannot be read (\(errorTypeName(error)))")
      return nil
    }
  }
}

extension MediatorRouteStore: HistoryRoute {}
