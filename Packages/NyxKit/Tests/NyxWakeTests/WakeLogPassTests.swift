import Foundation
import NyxDomain
import NyxFoundation
import NyxTor
import Testing
import os

@testable import NyxWake

/// A `WakeTor` over scripted statuses: it records the holds it was given and gave back.
final class FakeWakeTor: WakeTor, @unchecked Sendable {
  private let record = OSAllocatedUnfairLock(initialState: [String]())
  private let started = OSAllocatedUnfairLock(initialState: [TorBridgeChoice]())
  private let awake = OSAllocatedUnfairLock(initialState: [String]())
  private let statuses: [TorStatus]
  let route: TorRoute

  init(statuses: [TorStatus], route: TorRoute = TorRoute()) {
    self.statuses = statuses
    self.route = route
  }

  var calls: [String] { record.withLock { $0 } }

  /// The bridge choices Tor was started with.
  var bridges: [TorBridgeChoice] { started.withLock { $0 } }

  /// The wake reasons the pass took and gave back, in order.
  var awakeCalls: [String] { awake.withLock { $0 } }

  func holdAwake() async { awake.withLock { $0.append("hold") } }

  func releaseAwake() async { awake.withLock { $0.append("release") } }

  func statusUpdates() -> AsyncStream<TorStatus> {
    AsyncStream { continuation in
      for status in statuses { continuation.yield(status) }
    }
  }

  func start(choice: @Sendable () async throws -> TorBridgeChoice, hold: TorHold?) async throws
    -> TorStatus
  {
    // The controller reads the choice at the launch: one that cannot be read means no Tor start
    let bridges = try await choice()
    record.withLock { $0.append(hold == .wake ? "start" : "start other") }
    started.withLock { $0.append(bridges) }
    return .off
  }

  func release(_ hold: TorHold) async {
    record.withLock { $0.append(hold == .wake ? "release" : "release other") }
  }
}

/// A log reader over pages by `(day, from)`, which records what it was asked.
final class ScriptedLogReader: WakeLogReader, @unchecked Sendable {
  private let state = OSAllocatedUnfairLock(initialState: [String]())
  let pages: [String: WakeLogPage]
  let fails: Bool

  init(pages: [(UInt32, UInt64, WakeLogPage)], fails: Bool = false) {
    self.pages = Dictionary(uniqueKeysWithValues: pages.map { ("\($0.0)-\($0.1)", $0.2) })
    self.fails = fails
  }

  var reads: [String] { state.withLock { $0 } }

  func page(day: UInt32, from: UInt64) async throws -> WakeLogPage? {
    state.withLock { $0.append("\(day)-\(from)") }
    if fails { throw WakeLogReadError(reason: "down") }
    return pages["\(day)-\(from)"]
  }
}

struct WakeLogPassTests {
  private let folder = StoreFolder()
  private let notifier = RecordingWakeNotifier()
  private let day: UInt32 = 20_000
  private let key = Base64Url.encode(wakeKeyBytes)
  private let slot = wakeSlotId
  private var now: Int64 { Int64(day) * 86_400_000 + 61_000 }

  private func pass(
    tor: FakeWakeTor, reader: ScriptedLogReader, store: WakeTagStore,
    sleep: @escaping @Sendable (Duration) async throws -> Void, at moment: Int64? = nil,
    mirrored: Bool = true
  ) -> WakeLogPass {
    let now = moment ?? now
    if mirrored { try? store.setBridges(TorBridgeChoice()) }
    return WakeLogPass(
      tor: tor, reader: reader,
      hits: WakeHits(store: store, notifier: notifier, now: { now }), store: store, sleep: sleep,
      now: { now })
  }

  private let forever: @Sendable (Duration) async throws -> Void = { _ in
    try await Task.sleep(for: .seconds(3_600))
  }
  private let immediately: @Sendable (Duration) async throws -> Void = { _ in }

  @Test("with no key registered the pass starts nothing")
  func noKeys() async {
    let tor = FakeWakeTor(statuses: [.ready])
    let reader = ScriptedLogReader(pages: [])

    let done = await pass(tor: tor, reader: reader, store: folder.store(), sleep: forever).run()

    #expect(done)
    #expect(tor.calls.isEmpty)
    #expect(reader.reads.isEmpty)
  }

  @Test("the pass starts Tor, reads the log from the cursor, notifies and releases Tor")
  func reads() async throws {
    let store = folder.store()
    try store.sync([WakeKey(key: key)])
    try store.update {
      var next = $0
      next.cursor = WakeCursor(day: day, index: 2)
      return next
    }
    let own = WakeTags.tag(key: wakeKeyBytes, day: day, n: 5)
    let reader = ScriptedLogReader(pages: [
      (day, 0, WakeLogPage(day: day, firstIndex: 0, entries: [9, 8, 7, own])),
      (day, 4, WakeLogPage(day: day, firstIndex: 4, entries: [])),
    ])
    let tor = FakeWakeTor(statuses: [.bootstrapping(percent: 10), .ready])

    let done = await pass(tor: tor, reader: reader, store: store, sleep: forever).run()

    #expect(done)
    #expect(tor.calls == ["start", "release"])
    #expect(reader.reads == ["\(day)-0", "\(day)-4"])
    #expect(notifier.calls == [[.message]])
    #expect(store.read().cursor == WakeCursor(day: day, index: 4))
    #expect(store.read().pending == [slot])
  }

  @Test("earlier days are read from their first entry, up to today")
  func earlierDays() async throws {
    let store = folder.store()
    try store.sync([WakeKey(key: key)])
    try store.update {
      var next = $0
      next.cursor = WakeCursor(day: day - 1, index: 7)
      return next
    }
    let reader = ScriptedLogReader(pages: [
      (day - 1, 0, WakeLogPage(day: day - 1, firstIndex: 0, entries: [])),
      (day, 0, WakeLogPage(day: day, firstIndex: 0, entries: [])),
    ])

    let done = await pass(
      tor: FakeWakeTor(statuses: [.ready]), reader: reader, store: store, sleep: forever
    ).run()

    #expect(done)
    #expect(reader.reads == ["\(day - 1)-0", "\(day)-0"])
  }

  @Test("a new day is read only once 60 seconds of it have passed")
  func dayRollsAfterAMinute() async throws {
    let store = folder.store()
    try store.sync([WakeKey(key: key)])
    let midnight = Int64(day) * 86_400_000
    let reader = ScriptedLogReader(pages: [])

    _ = await pass(
      tor: FakeWakeTor(statuses: [.ready]), reader: reader, store: store, sleep: forever,
      at: midnight + 59_000
    ).run()

    #expect(reader.reads == ["\(day - 1)-0"])
  }

  @Test("a Tor that is not ready in time ends the pass with no notification and releases Tor")
  func notReady() async throws {
    let store = folder.store()
    try store.sync([WakeKey(key: key)])
    let reader = ScriptedLogReader(pages: [])
    let tor = FakeWakeTor(statuses: [.bootstrapping(percent: 30)])

    let done = await pass(tor: tor, reader: reader, store: store, sleep: immediately).run()

    #expect(!done)
    #expect(tor.calls == ["start", "release"])
    #expect(reader.reads.isEmpty)
    #expect(notifier.calls.isEmpty)
  }

  @Test("a stall is a step of the controller's ladder, so it does not end the pass")
  func stallDoesNotEndThePass() async throws {
    let store = folder.store()
    try store.sync([WakeKey(key: key)])
    let tor = FakeWakeTor(statuses: [.failed(code: "blocked"), .ready])

    let done = await pass(
      tor: tor, reader: ScriptedLogReader(pages: []), store: store, sleep: forever
    ).run()

    #expect(done)
  }

  @Test("a phone with no network ends the pass at once")
  func offlineEndsThePass() async throws {
    let store = folder.store()
    try store.sync([WakeKey(key: key)])
    let tor = FakeWakeTor(statuses: [.failed(code: "offline")], route: TorRoute(offline: true))

    let done = await pass(
      tor: tor, reader: ScriptedLogReader(pages: []), store: store, sleep: forever
    ).run()

    #expect(!done)
    #expect(tor.calls == ["start", "release"])
  }

  @Test("a log that cannot be read ends the pass and releases Tor")
  func unreadable() async throws {
    let store = folder.store()
    try store.sync([WakeKey(key: key)])
    let tor = FakeWakeTor(statuses: [.ready])

    let done = await pass(
      tor: tor, reader: ScriptedLogReader(pages: [], fails: true), store: store, sleep: forever
    ).run()

    #expect(!done)
    #expect(tor.calls == ["start", "release"])
  }

  @Test("Tor starts with the bridge choice the wake store holds, not one read from the keychain")
  func startsWithTheMirroredBridges() async throws {
    let store = folder.store()
    try store.sync([WakeKey(key: key)])
    try store.setBridges(TorBridgeChoice())
    let tor = FakeWakeTor(statuses: [.ready])

    _ = await pass(
      tor: tor, reader: ScriptedLogReader(pages: []), store: store, sleep: forever, mirrored: false
    ).run()

    #expect(tor.bridges == [TorBridgeChoice()])
  }

  @Test("with no bridge choice in the store Tor is not started, rather than started with none")
  func noMirroredBridges() async throws {
    let store = folder.store()
    try store.sync([WakeKey(key: key)])
    let tor = FakeWakeTor(statuses: [.ready])

    let done = await pass(
      tor: tor, reader: ScriptedLogReader(pages: []), store: store, sleep: forever, mirrored: false
    ).run()

    #expect(!done)
    #expect(tor.bridges.isEmpty)
    #expect(tor.calls == ["release"])
  }

  @Test(
    "the pass keeps the client awake as a counted reason and gives it back, never setting it asleep"
  )
  func holdsTheClientAwake() async throws {
    let store = folder.store()
    try store.sync([WakeKey(key: key)])
    let tor = FakeWakeTor(statuses: [.ready])

    _ = await pass(tor: tor, reader: ScriptedLogReader(pages: []), store: store, sleep: forever)
      .run()

    #expect(tor.awakeCalls == ["hold", "release"])
  }

  @Test("the read asks from a coarse boundary, never from the exact cursor")
  func asksFromACoarseBoundary() async throws {
    let store = folder.store()
    try store.sync([WakeKey(key: key)])
    try store.update {
      var next = $0
      next.cursor = WakeCursor(day: day, index: 5_000)
      return next
    }
    let reader = ScriptedLogReader(pages: [
      (day, 4_096, WakeLogPage(day: day, firstIndex: 4_096, entries: []))
    ])

    _ = await pass(
      tor: FakeWakeTor(statuses: [.ready]), reader: reader, store: store, sleep: forever
    ).run()

    #expect(reader.reads == ["\(day)-4096"])
  }

  @Test("a cursor on tomorrow, from a clock that is behind, is kept and does not trap the read")
  func keepsTomorrowsCursor() async throws {
    let store = folder.store()
    try store.sync([WakeKey(key: key)])
    try store.update {
      var next = $0
      next.cursor = WakeCursor(day: day + 1, index: 3)
      return next
    }

    let done = await pass(
      tor: FakeWakeTor(statuses: [.ready]), reader: ScriptedLogReader(pages: []), store: store,
      sleep: forever
    ).run()

    #expect(done)
    #expect(store.read().cursor == WakeCursor(day: day + 1, index: 3))
  }

  @Test("a page of another day or another start than asked for ends the pass and moves nothing")
  func refusesAPageThatIsNotTheAskedOne() async throws {
    for page in [
      WakeLogPage(
        day: day + 5, firstIndex: 0, entries: [WakeTags.tag(key: wakeKeyBytes, day: day + 5, n: 1)]),
      WakeLogPage(
        day: day, firstIndex: 4, entries: [WakeTags.tag(key: wakeKeyBytes, day: day, n: 1)]),
    ] {
      let store = folder.store()
      try store.sync([WakeKey(key: key)])
      let reader = ScriptedLogReader(pages: [(day, 0, page)])

      let done = await pass(
        tor: FakeWakeTor(statuses: [.ready]), reader: reader, store: store, sleep: forever, at: now
      ).run()

      #expect(!done)
      #expect(store.read().cursor == nil)
      #expect(store.read().pending.isEmpty)
    }
    #expect(notifier.calls.isEmpty)
  }

  @Test("a cursor ahead of today is dropped and the log is read from today's start")
  func clampsACursorFromTheFuture() async throws {
    let store = folder.store()
    try store.sync([WakeKey(key: key)])
    try store.update {
      var next = $0
      next.cursor = WakeCursor(day: day + 9, index: 3)
      return next
    }
    let own = WakeTags.tag(key: wakeKeyBytes, day: day, n: 0)
    let reader = ScriptedLogReader(pages: [
      (day, 0, WakeLogPage(day: day, firstIndex: 0, entries: [own])),
      (day, 1, WakeLogPage(day: day, firstIndex: 1, entries: [])),
    ])

    let done = await pass(
      tor: FakeWakeTor(statuses: [.ready]), reader: reader, store: store, sleep: forever
    ).run()

    #expect(done)
    #expect(reader.reads == ["\(day)-0", "\(day)-1"])
    #expect(notifier.calls == [[.message]])
    #expect(store.read().cursor == WakeCursor(day: day, index: 1))
  }
}
