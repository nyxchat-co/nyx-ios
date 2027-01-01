import NyxLogicTestSupport
import Testing
import os

@testable import NyxDomain

/// nyx-android's `OwedHistoryTest`.
@Suite(.timeLimit(.minutes(1)))
struct OwedHistoryTests {
  private let fetcher = ScriptedFetcher()
  private let clock = TestClock()
  private let open = StateCell(true)
  private let network = ViewModelEvents<Void>()
  private let isOwed = OSAllocatedUnfairLock(initialState: true)
  private let route = ScriptedRoute()
  private let owed: OwedHistory

  init() {
    owed = OwedHistory(
      fetcher: fetcher, route: route, isOwed: { [isOwed] in isOwed.withLock { $0 } },
      observeOpen: { [open] in open.observe() }, waitUntilOpen: {},
      observeNetwork: { [network] in network.stream }, sleeper: clock)
  }

  /// Lets the pause of `length` run out, once it has begun.
  private func pass(_ length: Duration) async {
    #expect(await clock.waitForSleepers(1))
    clock.advance(by: .seconds(10))
    guard length > .seconds(10) else { return }
    #expect(await clock.waitForSleepers(1))
    clock.advance(by: length - .seconds(10))
  }

  private func reaches(_ count: Int) async -> Bool {
    await waitUntil { fetcher.calls.count == count }
  }

  @Test("a failed try is repeated after growing pauses until the history is here, then never again")
  func repeatsUntilItIsHere() async {
    fetcher.script([.failed, .notOnNetwork, .done])
    owed.start()

    #expect(await reaches(1))
    await pass(.seconds(60))
    #expect(await reaches(2))
    await pass(.seconds(300))

    #expect(await waitUntil { owed.historyState == .settled })
    #expect(fetcher.calls.map(\.byPerson) == [false, false, false])
    #expect(fetcher.calls.map(\.answerWithin) == [.seconds(20), .seconds(600), .seconds(600)])
    #expect(clock.sleeperCount == 0)
  }

  @Test("tries follow closely while somebody waits, and take the long pauses afterwards")
  func closelyWhileAwaited() async {
    fetcher.script([.failed, .failed])
    owed.setAwaited(true)

    #expect(await reaches(1))
    await pass(.seconds(10))
    #expect(await reaches(2))
    await pass(.seconds(20))
    #expect(await reaches(3))
    owed.setAwaited(false)
    fetcher.finish(.failed)
    await pass(.seconds(60))

    #expect(await reaches(4))
    #expect(fetcher.calls.map(\.byPerson) == [true, true, true, false])
  }

  @Test("a tap ends the pause with a try of the person, and what comes by itself is none")
  func tapEndsThePause() async {
    fetcher.script([.failed])
    owed.start()
    #expect(await reaches(1))
    #expect(await clock.waitForSleepers(1))

    owed.tryNow()
    #expect(await reaches(2))
    fetcher.finish(.failed)
    await pass(.seconds(300))

    #expect(await reaches(3))
    #expect(fetcher.calls.map(\.byPerson) == [false, true, false])
  }

  @Test("a tap, or a screen that begins to wait, hurries the ask of the try at hand")
  func hurriesTheTryAtHand() async {
    owed.start()
    #expect(await reaches(1))
    #expect(owed.historyState == .trying)

    owed.tryNow()
    #expect(await waitUntil { fetcher.hurried == 1 })
    owed.setAwaited(true)

    #expect(await waitUntil { fetcher.hurried == 2 })
    #expect(fetcher.calls.count == 1)
  }

  @Test("another network ends the pause, though not before the shortest one is over")
  func anotherNetworkEndsThePause() async {
    fetcher.script([.failed])
    owed.start()
    #expect(await reaches(1))
    #expect(await clock.waitForSleepers(1))
    #expect(await waitUntil { network.subscriberCount == 1 })

    network.send(())
    #expect(fetcher.calls.count == 1)
    clock.advance(by: .seconds(10))

    #expect(await reaches(2))
  }

  @Test("a main device that has not answered is only waited for")
  func mainAwayHasNoPause() async {
    fetcher.script([.mainAway, .mainAway, .done])
    owed.start()

    #expect(await waitUntil { owed.historyState == .settled })
    #expect(fetcher.calls.count == 3)
    #expect(clock.sleeperCount == 0)
  }

  @Test("a lock ends the try and nothing runs until the next PIN, which takes no old tap")
  func followsTheSession() async {
    owed.start()
    #expect(await reaches(1))

    open.value = false
    #expect(await waitUntil { fetcher.cancelled == 1 && owed.historyState == nil })
    owed.tryNow()
    #expect(fetcher.calls.count == 1)

    open.value = true

    #expect(await reaches(2))
    #expect(fetcher.calls.map(\.byPerson) == [false, false])
  }

  @Test(
    "above Standard nothing goes unasked, and each try takes a tap",
    arguments: [PrivacyLevel.tor, .maximum])
  func aboveStandardTakesATap(level: PrivacyLevel) async {
    route.move(to: level)
    owed.start()
    #expect(await waitUntil { owed.historyState == .needsTap })
    #expect(fetcher.calls.isEmpty)

    owed.tryNow()
    #expect(await reaches(1))
    #expect(owed.historyState == .asking)
    fetcher.finish(.failed)

    #expect(await waitUntil { owed.historyState == .needsTap })
    #expect(fetcher.calls.map(\.byPerson) == [true])
    #expect(fetcher.calls.map(\.answerWithin) == [.seconds(20)])
    #expect(clock.sleeperCount == 0)
  }

  @Test("above Standard a screen that begins to wait is one try, and one left open is no other")
  func aScreenThatWaitsIsOneTry() async {
    route.move(to: .maximum)
    owed.setAwaited(true)
    #expect(await reaches(1))
    #expect(owed.historyState == .asking)

    fetcher.finish(.failed)

    #expect(await waitUntil { owed.historyState == .needsTap })
    #expect(fetcher.calls.map(\.byPerson) == [true])
    #expect(fetcher.calls.map(\.answerWithin) == [.seconds(20)])
    #expect(clock.sleeperCount == 0)

    // Coming to the front again is an act
    owed.setAwaited(false)
    owed.setAwaited(true)
    #expect(await reaches(2))
  }

  @Test("above Standard nothing is dialled once the act is older than a code")
  func anOldActDialsNothing() async {
    route.move(to: .tor)
    owed.tryNow()
    owed.start()
    #expect(await reaches(1))
    #expect(fetcher.mayDial == true)

    clock.advance(by: .seconds(TransferTiming.qrTtlSeconds))

    #expect(fetcher.mayDial == false)
  }

  @Test(
    "above Standard a screen that waits before the session opens is asked for, if it still waits",
    arguments: [true, false])
  func aScreenAheadOfTheSession(stays: Bool) async {
    route.move(to: .maximum)
    owed.start()
    #expect(await waitUntil { owed.historyState == .needsTap })
    // The join that is about to end: no session to speak of yet
    open.value = false
    #expect(await waitUntil { owed.historyState == nil })

    owed.setAwaited(true)
    if !stays { owed.setAwaited(false) }
    open.value = true

    if stays {
      #expect(await reaches(1))
      #expect(fetcher.calls.map(\.byPerson) == [true])
    } else {
      #expect(await waitUntil { owed.historyState == .needsTap })
      #expect(fetcher.calls.isEmpty)
    }
  }

  @Test("a tap older than a code when the session opens starts nothing")
  func aStaleTapIsNone() async {
    route.move(to: .maximum)
    owed.tryNow()
    clock.advance(by: .seconds(TransferTiming.qrTtlSeconds))

    owed.start()

    #expect(await waitUntil { owed.historyState == .needsTap })
    #expect(fetcher.calls.isEmpty)
  }

  @Test(
    "a try of the person ends on another network, and with the screen that waited for it",
    arguments: [true, false])
  func whatTheTryWasForEnds(byNetwork: Bool) async {
    route.move(to: .maximum)
    owed.setAwaited(true)
    #expect(await reaches(1))

    if byNetwork {
      #expect(await waitUntil { network.subscriberCount == 1 })
      network.send(())
    } else {
      owed.setAwaited(false)
    }

    #expect(await waitUntil { fetcher.cancelled == 1 && owed.historyState == .needsTap })
  }

  @Test("a history that is coming in is not ended by another network")
  func receivingGoesOn() async {
    route.move(to: .maximum)
    owed.tryNow()
    owed.start()
    #expect(await reaches(1))
    #expect(await waitUntil { network.subscriberCount == 1 })
    fetcher.receive()

    network.send(())
    owed.tryNow()

    #expect(await waitUntil { fetcher.hurried == 1 })
    #expect(fetcher.cancelled == 0)
    #expect(owed.historyState == .receiving)
  }

  @Test("a full disk waits for the person")
  func aFullDiskWaits() async {
    fetcher.script([.noSpace])
    owed.start()

    #expect(await waitUntil { owed.historyState == .noSpace })
    #expect(clock.sleeperCount == 0)
    #expect(fetcher.calls.count == 1)

    owed.tryNow()
    #expect(await reaches(2))
  }

  @Test("a failed transfer says so and is tried again")
  func aFailedTransferSaysSo() async {
    fetcher.script([.failed])
    owed.start()

    #expect(await waitUntil { owed.historyState == .failed })
    await pass(.seconds(60))
    #expect(await reaches(2))
  }

  @Test("while somebody waits, the code of a main device out of reach is soon dialled again")
  func redialsWhileAwaited() async {
    fetcher.script([.unreachable])
    owed.setAwaited(true)
    #expect(await reaches(1))
    #expect(await clock.waitForSleepers(1))

    clock.advance(by: OwedHistory.redial)

    #expect(await reaches(2))
  }

  @Test("a try under way ends when the level is raised", arguments: [false, true])
  func aRaiseEndsTheTry(awaited: Bool) async {
    if awaited {
      route.move(to: .tor)
      owed.setAwaited(true)
    } else {
      owed.start()
    }
    #expect(await reaches(1))

    route.move(to: .maximum)

    #expect(await waitUntil { fetcher.cancelled == 1 })
    if !awaited {
      #expect(await waitUntil { owed.historyState == .needsTap })
      #expect(fetcher.calls.count == 1)
    }
  }

  @Test("a raise under way lets nothing go unasked while the level still reads Standard")
  func aPendingRaiseTakesATap() async {
    route.setRaising(true)
    owed.start()

    #expect(await waitUntil { owed.historyState == .needsTap })
    #expect(fetcher.calls.isEmpty)
  }

  @Test("a raise that fails with the level unmoved lets the history come by itself again")
  func aFailedRaise() async {
    route.setRaising(true)
    owed.start()
    #expect(await waitUntil { owed.historyState == .needsTap })

    route.setRaising(false)

    #expect(await reaches(1))
    #expect(fetcher.calls.map(\.byPerson) == [false])
  }

  @Test("back at Standard the history comes by itself again")
  func standardAgain() async {
    route.move(to: .tor)
    owed.start()
    #expect(await waitUntil { owed.historyState == .needsTap })

    route.move(to: .standard)

    #expect(await reaches(1))
    #expect(fetcher.calls.map(\.byPerson) == [false])
  }

  @Test("an erase ends the try at hand and waits for it")
  func theEraseEndsTheTry() async {
    owed.start()
    #expect(await reaches(1))

    await owed.stopForErase()

    #expect(fetcher.cancelled == 1)
  }

  @Test(
    "a device that owes itself nothing, or has no main device, settles", arguments: [true, false])
  func settlesWithNothingToBring(owes: Bool) async {
    isOwed.withLock { $0 = owes }
    fetcher.script([.noMainDevice])
    owed.start()

    #expect(await waitUntil { owed.historyState == .settled })
    #expect(fetcher.calls.count == (owes ? 1 : 0))
  }
}

/// Answers each try with the next scripted outcome; with none left, a try lasts until `finish` or
/// until it is cancelled.
private final class ScriptedFetcher: HistoryFetcher {
  struct Call: Sendable {
    let answerWithin: Duration
    let byPerson: Bool
  }

  private struct State {
    var calls: [Call] = []
    var script: [HistoryFetchOutcome] = []
    var hurried = 0
    var cancelled = 0
    var held: AsyncStream<HistoryFetchOutcome>.Continuation?
    var mayDial: (@Sendable () -> Bool)?
    var onReceiving: (@Sendable () -> Void)?
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  var calls: [Call] { state.withLock { $0.calls } }
  var hurried: Int { state.withLock { $0.hurried } }
  var cancelled: Int { state.withLock { $0.cancelled } }
  /// Whether the last try may still dial.
  var mayDial: Bool? { state.withLock { $0.mayDial }?() }

  /// The history of the last try is on its way.
  func receive() { state.withLock { $0.onReceiving }?() }

  func script(_ outcomes: [HistoryFetchOutcome]) { state.withLock { $0.script = outcomes } }

  func finish(_ outcome: HistoryFetchOutcome) {
    state.withLock { $0.held }?.yield(outcome)
  }

  func fetch(
    answerWithin: Duration, byPerson: Bool, mayDial: @escaping @Sendable () -> Bool,
    onReceiving: @escaping @Sendable () -> Void
  ) async -> HistoryFetchOutcome {
    let (stream, held) = AsyncStream.makeStream(of: HistoryFetchOutcome.self)
    let scripted: HistoryFetchOutcome? = state.withLock { state in
      state.calls.append(Call(answerWithin: answerWithin, byPerson: byPerson))
      state.mayDial = mayDial
      state.onReceiving = onReceiving
      if !state.script.isEmpty { return state.script.removeFirst() }
      state.held = held
      return nil
    }
    if let scripted { return scripted }
    for await outcome in stream { return outcome }
    state.withLock { $0.cancelled += 1 }
    return .failed
  }

  func askNow() async { state.withLock { $0.hurried += 1 } }
}

/// The level as `MediatorRouteStore` tells it, with a raise that can be left under way.
private final class ScriptedRoute: HistoryRoute {
  private let level = StateCell(PrivacyLevel.standard)
  private let raising = StateCell(false)

  var privacyLevel: PrivacyLevel { level.value }
  var knownDirect: Bool { level.value == .standard && !raising.value }

  func move(to new: PrivacyLevel) { level.value = new }
  func setRaising(_ pending: Bool) { raising.value = pending }

  func observePrivacyLevel() -> AsyncStream<PrivacyLevel> { level.observe() }
  func observeRaisePending() -> AsyncStream<Bool> { raising.observe() }

  func whileDirect(_ send: @escaping @Sendable () async -> Void) async {
    guard knownDirect else { return }
    await withTaskGroup(of: Void.self) { group in
      group.addTask { await send() }
      group.addTask { [raising] in
        for await pending in raising.observe() where pending { return }
      }
      await group.next()
      group.cancelAll()
    }
  }
}
