import os

/// What one try to bring the history of its account to a linked device led to.
public enum HistoryFetchOutcome: Sendable, Equatable {
  case done
  /// This device has no main device to ask.
  case noMainDevice
  /// The main device has not answered yet. The ask stands, and the next try waits for its answer.
  case mainAway
  /// The main device could not listen, or this device could not reach it: not on the same network.
  case notOnNetwork
  /// The transfer broke off, or what came could not be filed.
  case failed
}

/// The linked device's side of the history transfer: asks the main device for the messages the
/// link snapshot left out, over the LAN.
public protocol HistoryFetcher: Sendable {
  /// One try, which waits up to `answerWithin` for the main device to answer; `onReceiving` is
  /// called once the history is on its way. It is `byPerson` while a person waits for it. A device
  /// that is on no local network could not dial, and asks for nothing.
  func fetch(
    answerWithin: Duration, byPerson: Bool, onReceiving: @escaping @Sendable () -> Void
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
  /// Above Standard nothing crosses the local network unasked: a tap brings it.
  case needsTap
  case receiving
}

/// The level as it bears on what may cross the local network. `MediatorRouteStore` is one.
public protocol HistoryRoute: Sendable {
  var privacyLevel: PrivacyLevel { get }

  /// Whether the level is read as Standard, chosen, and no raise of it is under way.
  var knownDirect: Bool { get }

  /// `privacyLevel`, the current value first and then each change.
  func observePrivacyLevel() -> AsyncStream<PrivacyLevel>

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
/// Above Standard, with all chats over Tor, a try neither asks nor dials unless the person started
/// it: a screen that waits (`setAwaited`) or a tap (`tryNow`). The level is read at each try, and a
/// try ends when it is raised. nyx-android's `OwedHistory`.
public final class OwedHistory: HistoryWatching {
  /// How long the first try waits for an answer before the person is told what to do.
  static let firstAnswer: Duration = .seconds(20)
  static let answer: Duration = .seconds(10 * 60)
  /// A network that comes and goes does not make the tries follow each other faster than this.
  static let leastPause: Duration = .seconds(10)
  /// The pauses after a failed try, the last one repeated. A try costs the main device something: a
  /// frame on the link pair asks it for a code, at Maximum too, and it then listens on the network
  /// for two minutes. Within those two minutes the same code is dialled again and nothing is asked.
  static let awaitedPauses: [Duration] = [10, 20, 40, 60].map { .seconds($0) }
  static let pauses: [Duration] = [60, 300, 900, 3600].map { .seconds($0) }

  private struct Flags {
    var started = false
    var awaited = false
    /// The count of wishes a try has taken.
    var served = 0
  }

  private let fetcher: any HistoryFetcher
  private let route: any HistoryRoute
  private let isOwed: @Sendable () async throws -> Bool
  private let observeOpen: @Sendable () -> AsyncStream<Bool>
  private let waitUntilOpen: @Sendable () async throws -> Void
  private let observeNetwork: @Sendable () -> AsyncStream<Void>
  private let sleeper: any Clock<Duration>
  private let state = StateCell<HistoryState?>(nil)
  private let wishes = StateCell(0)
  private let flags = OSAllocatedUnfairLock(initialState: Flags())
  private let tries = OSAllocatedUnfairLock<Task<Void, Never>?>(initialState: nil)

  /// - Parameters:
  ///   - isOwed: whether this is a linked device whose join is complete and whose history has not
  ///     arrived.
  ///   - observeOpen: whether a session is open here, unlocked and in no join, and each change.
  ///   - waitUntilOpen: returns once the open session can be used.
  ///   - observeNetwork: an element whenever this device may be on another network.
  public init(
    fetcher: any HistoryFetcher, route: any HistoryRoute,
    isOwed: @escaping @Sendable () async throws -> Bool,
    observeOpen: @escaping @Sendable () -> AsyncStream<Bool>,
    waitUntilOpen: @escaping @Sendable () async throws -> Void,
    observeNetwork: @escaping @Sendable () -> AsyncStream<Void>,
    sleeper: any Clock<Duration> = ContinuousClock()
  ) {
    self.fetcher = fetcher
    self.route = route
    self.isOwed = isOwed
    self.observeOpen = observeOpen
    self.waitUntilOpen = waitUntilOpen
    self.observeNetwork = observeNetwork
    self.sleeper = sleeper
  }

  public var historyState: HistoryState? { state.value }

  public func observeHistoryState() -> AsyncStream<HistoryState?> { state.observe() }

  public func setAwaited(_ awaited: Bool) {
    let begins = flags.withLock { flags in
      defer { flags.awaited = awaited }
      return awaited && !flags.awaited
    }
    if begins {
      start()
      tryNow()
    }
  }

  public func tryNow() {
    wishes.value &+= 1
  }

  /// Starts following the session; a second call does nothing.
  public func start() {
    let first = flags.withLock { flags in
      defer { flags.started = true }
      return !flags.started
    }
    guard first else { return }
    Task { [self] in
      var wasOpen = false
      for await open in observeOpen() where open != wasOpen {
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

  private var isAwaited: Bool { flags.withLock { $0.awaited } }

  /// Whether a wish came that no try has taken, which takes it.
  private func takeWish() -> Bool {
    let count = wishes.value
    return flags.withLock { flags in
      defer { flags.served = count }
      return flags.served != count
    }
  }

  /// Returns with the next wish that no try has taken; false when the caller was cancelled.
  private func nextWish() async -> Bool {
    for await _ in wishes.observe() where takeWish() { return true }
    return false
  }

  private func bring() async {
    guard (try? await waitUntilOpen()) != nil else { return }
    // A wish of the session before is over with it
    _ = takeWish()
    var wished = false
    var failures = 0
    var closely = isAwaited
    while !Task.isCancelled {
      if takeWish() { wished = true }
      let outcome = await tryOnce(byPerson: wished || isAwaited)
      if Task.isCancelled { return }
      if outcome == .done || outcome == .noMainDevice {
        state.value = .settled
        return
      }
      wished = false
      // Where nothing follows by itself the strip says so at once
      guard let outcome, isAwaited || route.knownDirect else {
        state.value = .needsTap
        wished = await untilTapOrStandard()
        failures = 0
        continue
      }
      state.value = .waiting
      // An ask with no answer stands, so the next round only goes on waiting for it
      if outcome != .mainAway {
        if closely != isAwaited { failures = 0 }
        closely = isAwaited
        wished = await pause(closely ? Self.awaitedPauses : Self.pauses, after: failures)
        failures += 1
      }
    }
  }

  /// Nil where the level takes the person for it and they did not start it.
  private func tryOnce(byPerson: Bool) async -> HistoryFetchOutcome? {
    do {
      guard try await isOwed() else { return .done }
    } catch {
      // What cannot be read now, as when the database closed under the try, is read by the next
      return .failed
    }
    if byPerson { return await attempt(byPerson: true) }
    let unasked = OSAllocatedUnfairLock<HistoryFetchOutcome?>(initialState: nil)
    await route.whileDirect { [self] in
      let outcome = await attempt(byPerson: false)
      unasked.withLock { $0 = outcome }
    }
    return unasked.withLock { $0 }
  }

  private func attempt(byPerson: Bool) async -> HistoryFetchOutcome {
    let first = state.value == nil
    if first || state.value == .needsTap { state.value = .trying }
    let before = route.privacyLevel
    return await withTaskGroup(of: HistoryFetchOutcome?.self) { group in
      group.addTask { [fetcher, state] in
        await fetcher.fetch(
          answerWithin: first ? Self.firstAnswer : Self.answer, byPerson: byPerson,
          onReceiving: { state.value = .receiving })
      }
      group.addTask { [self] in
        while await nextWish() { await fetcher.askNow() }
        return nil
      }
      group.addTask { [route] in
        for await level in route.observePrivacyLevel() where level > before { break }
        return nil
      }
      // The first to end is the try, or a raise of the level, which ends the try
      var outcome = HistoryFetchOutcome.failed
      for await ended in group {
        if let ended { outcome = ended }
        group.cancelAll()
      }
      return outcome
    }
  }

  /// Returns with a tap, true, or once the level lets a try go unasked.
  private func untilTapOrStandard() async -> Bool {
    await withTaskGroup(of: Bool.self) { group in
      group.addTask { [self] in await nextWish() }
      group.addTask { [route] in
        for await _ in route.observePrivacyLevel() where route.knownDirect { break }
        return false
      }
      let tapped = await group.next() ?? false
      group.cancelAll()
      return tapped
    }
  }

  /// Waits as long as `pauses` say after `failures` tries before, or until this device is on
  /// another network. True when the person ended it.
  private func pause(_ pauses: [Duration], after failures: Int) async -> Bool {
    let length = pauses[min(failures, pauses.count - 1)]
    let moved = StateCell(false)
    return await withTaskGroup(of: Bool?.self) { group in
      group.addTask { [self] in
        for await _ in observeNetwork() {
          moved.value = true
          break
        }
        return nil
      }
      group.addTask { [self] in
        guard (try? await sleeper.sleep(for: Self.leastPause)) != nil else { return false }
        await withTaskGroup(of: Void.self) { rest in
          rest.addTask { [self] in try? await sleeper.sleep(for: length - Self.leastPause) }
          rest.addTask { for await value in moved.observe() where value { return } }
          await rest.next()
          rest.cancelAll()
        }
        return false
      }
      group.addTask { [self] in await nextWish() ? true : nil }
      var wished = false
      for await ended in group {
        if let ended {
          wished = ended
          break
        }
      }
      group.cancelAll()
      return wished
    }
  }
}
