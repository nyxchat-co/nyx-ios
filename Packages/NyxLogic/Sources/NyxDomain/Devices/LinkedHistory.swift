import os

/// What one try to bring the history of its account to a linked device led to.
public enum HistoryFetchOutcome: Sendable, Equatable {
  case done
  /// This device has no main device to ask.
  case noMainDevice
  /// The main device has not answered yet. The ask stands, and the next try waits for its answer.
  case mainAway
  /// The main device could not listen, or this device is on no local network.
  case notOnNetwork
  /// The main device listens and could not be reached: not on the same network. The next call
  /// dials its code again and asks for nothing.
  case unreachable
  /// The transfer broke off, or what came could not be filed.
  case failed
  /// This device has no room for the history.
  case noSpace
}

/// The linked device's side of the history transfer: asks the main device for the messages the
/// link snapshot left out, over the LAN.
public protocol HistoryFetcher: Sendable {
  /// One try, which waits up to `answerWithin` for the main device to answer; `onReceiving` is
  /// called once the history is on its way. It is `byPerson` while a person waits for it. A device
  /// that is on no local network could not dial, and asks for nothing. Nothing is dialled once
  /// `mayDial` is false, and a code that came too late for it is kept for the next call.
  func fetch(
    answerWithin: Duration, byPerson: Bool, mayDial: @escaping @Sendable () -> Bool,
    onReceiving: @escaping @Sendable () -> Void
  ) async -> HistoryFetchOutcome

  /// The person wants it now, while a try waits for the main device: the ask that lies there goes
  /// at once.
  func askNow() async
}

/// An ask for the history that the main device has not answered.
public struct HistoryAsk: Sendable, Equatable {
  public let id: String
  /// When it was made, by the wall clock of this device.
  public let at: Int64

  public init(id: String, at: Int64) {
    self.id = id
    self.at = at
  }
}

/// Where this device keeps what it knows of the history of its account, across restarts. A
/// sign-out and an erase clear it, no backup carries it, and a join that completes writes it anew.
public protocol HistoryArrival: Sendable {
  /// Whether this device joined with a version that brings the history by itself, and the history
  /// is not here yet. A device linked before that has no mark and asks for nothing by itself: a chat
  /// cleared there left no tombstones for our own messages, which would come back.
  func isOwed() throws -> Bool

  func markArrived() throws

  func ask() throws -> HistoryAsk?

  func setAsk(_ ask: HistoryAsk?) throws
}

/// Where a linked device is with the message history of its account.
public enum HistoryState: Sendable, Equatable {
  /// It is here, or this device never owed it.
  case settled
  /// The first try of this session, before it is known whether the main device can be reached.
  case trying
  /// The main device was not reached, and is tried again by itself.
  case waiting
  /// It is not tried by itself, and the person has to ask for it.
  case needsTap
  /// The person asked for it where it is not tried by itself, and the main device has not answered
  /// yet.
  case asking
  /// The transfer broke off, or what came could not be filed. Tried again by itself.
  case failed
  /// This device has no room for it. The main device would send all of it again for nothing, so
  /// the person has to ask for the next try.
  case noSpace
  case receiving
}

/// The level as it bears on what may cross the local network. `MediatorRouteStore` is one.
public protocol HistoryRoute: Sendable {
  var privacyLevel: PrivacyLevel { get }

  /// Whether the level is read as Standard, chosen, and no raise of it is under way.
  var knownDirect: Bool { get }

  /// `privacyLevel`, the current value first and then each change.
  func observePrivacyLevel() -> AsyncStream<PrivacyLevel>

  /// Whether a raise of the level is under way, the current value first and then each change. One
  /// that fails moves no level.
  func observeRaisePending() -> AsyncStream<Bool>

  /// Runs `send` only while `knownDirect` holds, and cancels it when a raise starts.
  func whileDirect(_ send: @escaping @Sendable () async -> Void) async
}

/// What a screen reads and does of `OwedHistory`.
public protocol HistoryWatching: Sendable {
  /// Nil while it cannot be told: no session is open, or this device is still joining.
  var historyState: HistoryState? { get }

  /// `historyState` and each change to it.
  func observeHistoryState() -> AsyncStream<HistoryState?>

  /// Whether somebody waits for the history on the screen: the tries then follow each other
  /// closely. Starts the tries where nothing has yet.
  func setAwaited(_ awaited: Bool)

  /// The person wants the history now: a pause ends, and an ask that waits for the link of the
  /// pair goes at once.
  func tryNow()
}

/// Brings the message history of the main device to a linked one, once, with nobody asking for it:
/// right after the join, and where that did not work in every open session after it until it is
/// here (`HistoryArrival`). It follows the session: a lock ends the try at hand, and the next PIN
/// starts another. One try runs at a time. A try nobody waits for dials no mailbox.
///
/// Above Standard, with all chats over Tor, only an act of the person starts a try, `tryNow()` or
/// a screen that begins to wait (`setAwaited(_:)`): whoever watches the local network sees in a
/// transfer that the two devices belong together. The act is for the network this device is on and
/// for the life of one code: nothing is dialled after either has ended, the time asleep counted. A
/// change of the level ends the try at hand. nyx-android's `OwedHistory`.
public final class OwedHistory: HistoryWatching {
  /// How long a try a person waits for waits for an answer before they are told what to do.
  static let firstAnswer: Duration = .seconds(20)
  static let answer: Duration = .seconds(10 * 60)
  /// How long after an act of the person its try may still dial: the life of one code.
  static let wishLasts: Duration = .seconds(TransferTiming.qrTtlSeconds)
  /// A network that comes and goes does not make the tries follow each other faster than this.
  static let leastPause: Duration = .seconds(10)
  /// The pause before the code at hand is dialled again while somebody waits.
  static let redial: Duration = .seconds(3)
  /// The pauses after a failed try, the last one repeated. A try costs the main device something: a
  /// frame on the link pair asks it for a code, at Maximum too, and it then listens on the network
  /// for two minutes. Within those two minutes the same code is dialled again and nothing is asked.
  static let awaitedPauses: [Duration] = [10, 20, 40, 60].map { .seconds($0) }
  static let pauses: [Duration] = [60, 300, 900, 3600].map { .seconds($0) }

  private struct Flags {
    var started = false
    /// The count of wishes a try has taken.
    var served = 0
    /// The last history found no room here.
    var full = false
  }

  /// When the person asked for a try, or began to wait for one, by `elapsed`.
  private struct Wish: Equatable {
    var count = 0
    var at: Duration = .zero
  }

  /// What came first in a try.
  private enum Ended {
    case tried(HistoryFetchOutcome)
    /// What the try was started for no longer holds.
    case overtaken
    case nothing
  }

  private let fetcher: any HistoryFetcher
  private let route: any HistoryRoute
  private let isOwed: @Sendable () async throws -> Bool
  private let observeOpen: @Sendable () -> AsyncStream<Bool>
  private let waitUntilOpen: @Sendable () async throws -> Void
  private let observeNetwork: @Sendable () -> AsyncStream<Void>
  private let sleeper: any Clock<Duration>
  /// The time that passed, sleep of the device included.
  private let elapsed: @Sendable () -> Duration
  private let state = StateCell<HistoryState?>(nil)
  private let wishes = StateCell(Wish())
  private let awaited = StateCell(false)
  private let flags = OSAllocatedUnfairLock(initialState: Flags())
  private let tries = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)

  /// - Parameters:
  ///   - isOwed: whether this is a linked device whose join is complete and whose history has not
  ///     arrived.
  ///   - observeOpen: whether a session is open here, unlocked and in no join, and each change.
  ///   - waitUntilOpen: returns once the open session can be used.
  ///   - observeNetwork: an element whenever this device may be on another network.
  public init<Timer: Clock>(
    fetcher: any HistoryFetcher, route: any HistoryRoute,
    isOwed: @escaping @Sendable () async throws -> Bool,
    observeOpen: @escaping @Sendable () -> AsyncStream<Bool>,
    waitUntilOpen: @escaping @Sendable () async throws -> Void,
    observeNetwork: @escaping @Sendable () -> AsyncStream<Void>,
    sleeper: Timer = ContinuousClock()
  ) where Timer.Duration == Duration {
    self.fetcher = fetcher
    self.route = route
    self.isOwed = isOwed
    self.observeOpen = observeOpen
    self.waitUntilOpen = waitUntilOpen
    self.observeNetwork = observeNetwork
    self.sleeper = sleeper
    let start = sleeper.now
    elapsed = { start.duration(to: sleeper.now) }
  }

  public var historyState: HistoryState? { state.value }

  public func observeHistoryState() -> AsyncStream<HistoryState?> { state.observe() }

  public func setAwaited(_ awaited: Bool) {
    if self.awaited.compareAndSet(expected: !awaited, newValue: awaited) && awaited {
      start()
      tryNow()
    }
  }

  public func tryNow() {
    let now = elapsed()
    var wish = wishes.value
    while !wishes.compareAndSet(expected: wish, newValue: Wish(count: wish.count &+ 1, at: now)) {
      wish = wishes.value
    }
  }

  /// Starts following the session; a second call does nothing.
  public func start() {
    let first = flags.withLock { flags in
      defer { flags.started = true }
      return !flags.started
    }
    guard first else { return }
    Task { [self] in
      var wasOpen: Bool?
      for await open in observeOpen() where open != wasOpen {
        // A wish of a session that ends is over with it, and so is one made while none was open,
        // unless a screen still waits as one opens: at the end of a join the screen and the
        // session hear of it in no set order
        if wasOpen != nil && !(open && isAwaited) { _ = takeWish() }
        wasOpen = open
        await endTry()
        state.value = nil
        let next = open ? Task { await bring() } : nil
        tries.withLock { $0 = next }
      }
      tries.withLock { $0 }?.cancel()
    }
  }

  /// The erase: ends the try at hand and waits for it, so that it files nothing into what goes.
  public func stopForErase() async {
    await endTry()
  }

  private func endTry() async {
    let running = tries.withLock { $0 }
    running?.cancel()
    await running?.value
  }

  private var isAwaited: Bool { awaited.value }

  /// When the wish no try has taken was made, which takes it; nil when there is none, or it is too
  /// old to dial for.
  private func takeWish() -> Duration? {
    let wish = wishes.value
    let taken = flags.withLock { flags in
      defer { flags.served = wish.count }
      return flags.served == wish.count
    }
    return taken || elapsed() - wish.at >= Self.wishLasts ? nil : wish.at
  }

  /// Returns with the next wish that no try has taken; nil when the caller was cancelled.
  private func nextWish() async -> Duration? {
    for await _ in wishes.observe() {
      if let at = takeWish() { return at }
    }
    return nil
  }

  private func bring() async {
    guard (try? await waitUntilOpen()) != nil else { return }
    var wish: Duration?
    var failures = 0
    var closely = isAwaited
    while !Task.isCancelled {
      if let asked = takeWish() { wish = asked }
      let level = route.privacyLevel
      var alone = true
      let outcome: HistoryFetchOutcome?
      do {
        let owed = try await isOwed()
        alone = route.knownDirect
        let full = flags.withLock { $0.full }
        if !owed {
          outcome = .done
        } else if wish != nil || alone && !full {
          outcome = await tryOnce(wish: wish, level: level, alone: alone)
        } else {
          state.value = full ? .noSpace : .needsTap
          wish = await pause(nil, at: level, direct: alone)
          continue
        }
      } catch {
        // What cannot be read now, as when the database closed under the try, is read by the next
        outcome = .failed
      }
      if Task.isCancelled { return }
      let full = outcome == .noSpace
      flags.withLock { $0.full = full }
      let ended = outcome.map(Self.state(after:))
      if let ended, alone || ended == .settled { state.value = ended }
      if ended == .settled { return }
      // An ask with no answer stands, so the next round only goes on waiting for it. A try of the
      // person is not repeated
      if !alone || full || outcome == nil || outcome == .mainAway {
        wish = nil
      } else if outcome == .unreachable && isAwaited {
        // The main device listens under its code for two minutes: a dial costs it nothing
        wish = await pause(Self.redial, at: level, direct: route.knownDirect)
      } else {
        if closely != isAwaited { failures = 0 }
        closely = isAwaited
        let pauses = closely ? Self.awaitedPauses : Self.pauses
        wish = await pause(
          pauses[min(failures, pauses.count - 1)], at: level, direct: route.knownDirect)
        failures += 1
      }
    }
  }

  private static func state(after outcome: HistoryFetchOutcome) -> HistoryState {
    switch outcome {
    case .done, .noMainDevice: .settled
    case .mainAway, .notOnNetwork, .unreachable: .waiting
    case .failed: .failed
    case .noSpace: .noSpace
    }
  }

  /// One try, `alone` or for the `wish` of the person. Nil when it ended because `level` no longer
  /// holds, or because what the person asked for did: this device is on another network now, or
  /// the screen that waited went away before anything came.
  private func tryOnce(wish: Duration?, level: PrivacyLevel, alone: Bool) async
    -> HistoryFetchOutcome?
  {
    // A try that goes by itself ends when a raise starts, before the level says so
    guard alone else { return await attempt(wish: wish, level: level, alone: false) }
    let unasked = OSAllocatedUnfairLock<HistoryFetchOutcome?>(initialState: nil)
    await route.whileDirect { [self] in
      let outcome = await attempt(wish: wish, level: level, alone: true)
      unasked.withLock { $0 = outcome }
    }
    return unasked.withLock { $0 }
  }

  private func attempt(wish: Duration?, level: PrivacyLevel, alone: Bool) async
    -> HistoryFetchOutcome?
  {
    let first = state.value == nil
    if !alone {
      state.value = .asking
    } else {
      switch state.value {
      case nil: state.value = .trying
      case .needsTap, .noSpace, .asking: state.value = .waiting
      default: break
      }
    }
    let forScreen = !alone && isAwaited
    let asked = OSAllocatedUnfairLock(initialState: wish ?? .zero)
    // A connection that stands stays on the network it was made on
    let moves = alone ? nil : observeNetwork()
    return await withTaskGroup(of: Ended.self) { group in
      group.addTask { [self] in
        // While somebody waits the rounds are short: each sends an ask that still lies here again
        let answerWithin = first || !alone || isAwaited ? Self.firstAnswer : Self.answer
        return .tried(
          await fetcher.fetch(
            answerWithin: answerWithin, byPerson: wish != nil || isAwaited,
            mayDial: { [elapsed] in alone || elapsed() - asked.withLock { $0 } < Self.wishLasts },
            onReceiving: { [state] in state.value = .receiving }))
      }
      group.addTask { [self] in
        while let at = await nextWish() {
          asked.withLock { $0 = at }
          await fetcher.askNow()
        }
        return .nothing
      }
      group.addTask { [route] in
        for await now in route.observePrivacyLevel() where now != level { return .overtaken }
        return .nothing
      }
      if forScreen {
        group.addTask { [awaited, state] in
          for await shown in awaited.observe() where !shown && state.value != .receiving {
            return .overtaken
          }
          return .nothing
        }
      }
      if let moves {
        group.addTask { [state] in
          for await _ in moves where state.value != .receiving { return .overtaken }
          return .nothing
        }
      }
      var outcome: HistoryFetchOutcome?
      for await ended in group {
        if case .nothing = ended { continue }
        if case .tried(let tried) = ended { outcome = tried }
        break
      }
      group.cancelAll()
      return outcome
    }
  }

  /// Waits for `length`, or until this device is on another network, and for nil without end; a
  /// level other than `level`, or a `knownDirect` other than `direct`, ends either. The wish of the
  /// person when that ended it.
  private func pause(_ length: Duration?, at level: PrivacyLevel, direct: Bool) async -> Duration? {
    await withTaskGroup(of: Duration?.self) { group in
      group.addTask { [self] in await nextWish() }
      group.addTask { [route] in
        for await now in route.observePrivacyLevel()
        where now != level || route.knownDirect != direct { break }
        return nil
      }
      group.addTask { [route] in
        for await _ in route.observeRaisePending() where route.knownDirect != direct { break }
        return nil
      }
      if let length {
        group.addTask { [self] in
          await waitOut(length)
          return nil
        }
      }
      let wish = await group.next() ?? nil
      group.cancelAll()
      return wish
    }
  }

  private func waitOut(_ length: Duration) async {
    let moves = observeNetwork()
    let moved = StateCell(false)
    await withTaskGroup(of: Void.self) { group in
      group.addTask {
        for await _ in moves {
          moved.value = true
          break
        }
      }
      let least = min(length, Self.leastPause)
      if (try? await sleeper.sleep(for: least)) != nil, length > least {
        await withTaskGroup(of: Void.self) { rest in
          rest.addTask { [self] in try? await sleeper.sleep(for: length - least) }
          rest.addTask { for await value in moved.observe() where value { return } }
          await rest.next()
          rest.cancelAll()
        }
      }
      group.cancelAll()
    }
  }
}
