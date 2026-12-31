import Foundation
import NyxDomain
import NyxFoundation
import NyxTor
import Testing
import os

@testable import NyxWake

/// A streamer that sends the pages it was given and ends, and records where it was asked to start.
final class ScriptedStreamer: WakeLogStreamer, @unchecked Sendable {
  private let asked = OSAllocatedUnfairLock(initialState: [String]())
  private let pages: [WakeLogPage]

  init(pages: [WakeLogPage]) { self.pages = pages }

  var starts: [String] { asked.withLock { $0 } }

  func stream(day: UInt32, from: UInt64, attempt: Int) -> AsyncThrowingStream<
    WakeLogPage, any Error
  > {
    asked.withLock { $0.append("\(day)-\(from)") }
    return AsyncThrowingStream { continuation in
      for page in pages { continuation.yield(page) }
      continuation.finish()
    }
  }
}

struct WakeFollowerTests {
  private let folder = StoreFolder()
  private let notifier = RecordingWakeNotifier()
  private let day: UInt32 = 20_000
  private let key = Base64Url.encode(wakeKeyBytes)
  private let slot = wakeSlotId
  private let handed = OSAllocatedUnfairLock(initialState: [Set<String>]())
  private var now: Int64 { Int64(day) * 86_400_000 + 61_000 }

  private func follower(
    _ streamer: ScriptedStreamer, store: WakeTagStore, owed: Set<String> = []
  ) -> WakeFollower {
    let now = now
    let handed = handed
    return WakeFollower(
      tor: FakeWakeTor(statuses: [.ready]), bridges: { TorBridgeChoice() }, streamer: streamer,
      hits: WakeHits(store: store, notifier: notifier, now: { now }), store: store,
      onHits: { keys in
        handed.withLock { $0.append(keys) }
        return owed
      },
      // One stream, then the follower ends
      sleep: { _ in throw CancellationError() }, now: { now })
  }

  private func own(_ n: Int) -> UInt64 { WakeTags.tag(key: wakeKeyBytes, day: day, n: n) }

  private func waitForHits() async throws {
    for _ in 0..<200 where handed.withLock({ $0.isEmpty }) {
      try await Task.sleep(for: .milliseconds(10))
    }
  }

  @Test("a page that hit a key reaches the catch-up, and is pending no longer once it is up")
  func hitGoesToTheScheduler() async throws {
    let store = folder.store()
    try store.sync([WakeKey(key: key)])
    try store.update {
      var next = $0
      next.cursor = WakeCursor(day: day, index: 2)
      return next
    }
    let streamer = ScriptedStreamer(pages: [
      WakeLogPage(day: day, firstIndex: 0, entries: [7, 8, 9, own(1)])
    ])

    await follower(streamer, store: store).run()
    try await waitForHits()

    #expect(streamer.starts == ["\(day)-0"])
    #expect(handed.withLock { $0 } == [[slot]])
    for _ in 0..<200 where !store.read().pending.isEmpty {
      try await Task.sleep(for: .milliseconds(10))
    }
    #expect(store.read().pending.isEmpty)
    #expect(store.read().cursor == WakeCursor(day: day, index: 4))
    #expect(notifier.calls == [[.message]])
  }

  @Test("a frame that is not the next page ends the stream and moves nothing")
  func refusesAFrameOutOfPlace() async throws {
    for page in [
      WakeLogPage(day: day, firstIndex: 5, entries: [own(1)]),
      WakeLogPage(
        day: day + 40, firstIndex: 0,
        entries: [WakeTags.tag(key: wakeKeyBytes, day: day + 40, n: 1)]),
    ] {
      let store = folder.store()
      try store.sync([WakeKey(key: key)])
      try store.update {
        var next = $0
        next.cursor = WakeCursor(day: day, index: 2)
        return next
      }

      await follower(ScriptedStreamer(pages: [page]), store: store).run()

      #expect(store.read().cursor == WakeCursor(day: day, index: 2))
      #expect(store.read().pending.isEmpty)
    }
    #expect(handed.withLock { $0.isEmpty })
    #expect(notifier.calls.isEmpty)
  }

  @Test("a cursor ahead of today starts the stream from today")
  func startsFromTodayWhenTheCursorIsAhead() async throws {
    let store = folder.store()
    try store.sync([WakeKey(key: key)])
    try store.update {
      var next = $0
      next.cursor = WakeCursor(day: day + 9, index: 3)
      return next
    }
    let streamer = ScriptedStreamer(pages: [])

    await follower(streamer, store: store).run()

    #expect(streamer.starts == ["\(day)-0"])
  }

  @Test("the stream asks from a coarse boundary, not from the exact cursor")
  func asksFromACoarseBoundary() async throws {
    let store = folder.store()
    try store.sync([WakeKey(key: key)])
    try store.update {
      var next = $0
      next.cursor = WakeCursor(day: day, index: 9_000)
      return next
    }
    let streamer = ScriptedStreamer(pages: [])

    await follower(streamer, store: store).run()

    #expect(streamer.starts == ["\(day)-8192"])
  }

  @Test("what the app was closed for stays pending until its mailbox is up")
  func pendingUntilCaughtUp() async throws {
    let store = folder.store()
    try store.sync([WakeKey(key: key)])
    try store.update {
      var next = $0
      next.pending = [slot]
      return next
    }
    let folder = folder
    let slot = slot

    // Tor is down: the catch-up does not return, and the app is ended here
    await store.catchUpPending { _ in
      #expect(folder.store().read().pending == [slot])
      return [slot]
    }
    #expect(folder.store().read().pending == [slot])

    await store.catchUpPending { _ in [] }
    #expect(folder.store().read().pending.isEmpty)
  }

  @Test("a hit on the stream is pending while its mailbox is not up")
  func hitPendingWhileCaughtUp() async throws {
    let store = folder.store()
    try store.sync([WakeKey(key: key)])
    let streamer = ScriptedStreamer(pages: [WakeLogPage(day: day, firstIndex: 0, entries: [own(1)])]
    )
    let now = now
    let handed = handed
    let follower = WakeFollower(
      tor: FakeWakeTor(statuses: [.ready]), bridges: { TorBridgeChoice() }, streamer: streamer,
      hits: WakeHits(store: store, notifier: notifier, now: { now }), store: store,
      onHits: { keys in
        handed.withLock { $0.append(keys) }
        // As a catch-up that waits for Tor
        try? await Task.sleep(for: .seconds(30))
        return keys
      }, sleep: { _ in throw CancellationError() }, now: { now })

    let running = Task { await follower.run() }
    defer { running.cancel() }
    try await waitForHits()
    try await Task.sleep(for: .milliseconds(100))

    #expect(folder.store().read().pending == [slot])
  }

  @Test("keys the catch-up did not reach stay pending")
  func owedKeysComeBack() async throws {
    let store = folder.store()
    try store.sync([WakeKey(key: key)])
    let streamer = ScriptedStreamer(pages: [WakeLogPage(day: day, firstIndex: 0, entries: [own(1)])]
    )

    await follower(streamer, store: store, owed: [slot]).run()
    try await waitForHits()
    for _ in 0..<200 where store.read().pending.isEmpty {
      try await Task.sleep(for: .milliseconds(10))
    }

    #expect(store.read().pending == [slot])
  }
}
