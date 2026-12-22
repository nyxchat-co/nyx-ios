import Foundation
import NyxFoundation
import NyxTestSupport
import Testing
import os

@testable import NyxNetwork

/// The pieces of `URLSessionWebSocketTransport` that behave as OkHttp's `RealWebSocket`: the phase
/// and the 16 MiB send queue (`WebSocketTransportState`), the ping watchdog (`PingWatchdog`), and
/// the events (`WebSocketEvent`); one socket of the pinned session that cannot connect; and
/// sockets of the pinned session to a WebSocket server on the loopback interface
/// (`LoopbackWebSocketServer`), for the frames, the closes, the pings and the send queue of a real
/// `URLSessionWebSocketTask`.
@Suite(.timeLimit(.minutes(1)))
struct WebSocketTransportTests {
  // MARK: - WebSocketTransportState

  @Test("frames are taken while the socket connects or is open, and refused once it closes")
  func phases() {
    var state = WebSocketTransportState(maxQueuedBytes: 100)
    var results: [WebSocketTransportState.Enqueue] = []
    results.append(state.enqueue(10))

    let opened = state.open()
    let phaseOpen = state.phase
    results.append(state.enqueue(10))

    let closing = state.beginClosing()
    let closingAgain = state.beginClosing()
    results.append(state.enqueue(1))
    // An upgrade that completes after the close was asked for is still reported
    let openedWhileClosing = state.open()
    let phaseClosing = state.phase

    let loops = state.finish()
    let loopsAgain = state.finish()
    results.append(state.enqueue(1))
    let openedWhenDone = state.open()
    let closingWhenDone = state.beginClosing()

    #expect(results == [.queued, .queued, .refused, .refused])
    #expect(opened && phaseOpen == .open)
    #expect(closing && !closingAgain)
    #expect(openedWhileClosing && phaseClosing == .closing)
    #expect(loops == [] && loopsAgain == nil)
    #expect(!openedWhenDone && !closingWhenDone)
    #expect(state.phase == .done)
  }

  @Test("the queue holds up to its limit, and a frame past it overflows until frames are written")
  func queueLimit() {
    let limit = URLSessionWebSocketTransport.maxQueuedBytes
    var state = WebSocketTransportState(maxQueuedBytes: limit)

    var results = [state.enqueue(limit - 1), state.enqueue(1), state.enqueue(1)]
    let queued = state.queuedBytes
    state.written(1)
    results.append(state.enqueue(1))

    #expect(results == [.queued, .queued, .overflow, .queued])
    #expect(queued == limit)
  }

  @Test("the queue's limit is OkHttp's 16 MiB, and an overflow closes with 1001")
  func okHttpLimits() {
    #expect(URLSessionWebSocketTransport.maxQueuedBytes == 16_777_216)
    #expect(URLSessionWebSocketTransport.closeGoingAway == 1_001)
  }

  @Test("the task's close or completion stops the frames, and leaves the end to running loops")
  func ending() {
    var connecting = WebSocketTransportState(maxQueuedBytes: 100)
    let connectingLoopsRun = connecting.ending()
    let connectingPhase = connecting.phase

    var open = WebSocketTransportState(maxQueuedBytes: 100)
    _ = open.open()
    _ = open.keep([Task<Void, Never> {}])
    let openLoopsRun = open.ending()
    let refused = open.enqueue(1)
    let closeAsked = open.beginClosing()

    var done = WebSocketTransportState(maxQueuedBytes: 100)
    _ = done.finish()
    let doneLoopsRun = done.ending()

    #expect(!connectingLoopsRun && connectingPhase == .closing)
    #expect(openLoopsRun && open.phase == .closing)
    #expect(refused == .refused && !closeAsked)
    #expect(!doneLoopsRun && done.phase == .done)
  }

  @Test("a frame or a ping that fails to go out fails the socket only while it connects or is open")
  func liveness() {
    var state = WebSocketTransportState(maxQueuedBytes: 100)
    let connecting = state.isLive
    _ = state.open()
    let open = state.isLive
    _ = state.beginClosing()
    let closing = state.isLive
    _ = state.finish()

    #expect(connecting && open)
    #expect(!closing && !state.isLive)
  }

  @Test("the loops are kept until the socket is done, and handed back once to be cancelled")
  func loops() {
    var state = WebSocketTransportState(maxQueuedBytes: 1)
    let loop = Task<Void, Never> {}

    let kept = state.keep([loop])
    let handedBack = state.finish()
    let keptWhenDone = state.keep([loop])

    #expect(kept && !keptWhenDone)
    #expect(handedBack == [loop])
    #expect(state.loops.isEmpty)
  }

  // MARK: - PingWatchdog

  @Test("a ping goes out each tick while the last one got its pong")
  func pingsWithPongs() {
    var watchdog = PingWatchdog()
    var ticks: [PingWatchdog.Tick] = []

    for _ in 0..<3 {
      ticks.append(watchdog.tick(interval: .seconds(30)))
      watchdog.pongReceived()
    }

    #expect(ticks == [.sendPing, .sendPing, .sendPing])
    #expect(watchdog.sentPings == 3)
    #expect(watchdog.receivedPongs == 3)
  }

  @Test("a tick with the last ping unanswered fails the socket, with OkHttp's message")
  func missedPong() {
    var watchdog = PingWatchdog()
    let first = watchdog.tick(interval: .seconds(30))
    let missed = watchdog.tick(interval: .seconds(30))

    var answered = PingWatchdog()
    for _ in 0..<2 {
      _ = answered.tick(interval: .seconds(30))
      answered.pongReceived()
    }
    _ = answered.tick(interval: .seconds(30))
    let missedLater = answered.tick(interval: .seconds(30))

    #expect(first == .sendPing)
    #expect(
      missed
        == .fail("sent ping but didn't receive pong within 30000ms (after 0 successful ping/pongs)")
    )
    #expect(
      missedLater
        == .fail("sent ping but didn't receive pong within 30000ms (after 2 successful ping/pongs)")
    )
  }

  @Test("the app pings every 30 s and reads frames of up to 5 MiB")
  func intervals() {
    #expect(AppConstants.Network.pingInterval == .seconds(30))
    #expect(AppConstants.WebSocket.maxInboundFrameBytes == 5_242_880)
  }

  // MARK: - WebSocketEvent

  @Test("an event describes its case and its frame's length, never its text")
  func eventDescription() {
    #expect(WebSocketEvent.text("secret frame").description == "text(12 bytes)")
    #expect(WebSocketEvent.closed(code: 1000, reason: "a reason").description == "closed(1000)")
    #expect(WebSocketEvent.failed(reason: "read: URLError -1005").description.contains("-1005"))
    #expect(!WebSocketEvent.opened.isTerminal)
    #expect(!WebSocketEvent.text("").isTerminal)
    #expect(WebSocketEvent.closed(code: 1000, reason: "").isTerminal)
    #expect(WebSocketEvent.failed(reason: "").isTerminal)
  }

  // MARK: - A socket of the pinned session

  @Test("a socket that cannot connect reports one failure, ends its events, and takes no frame")
  func cannotConnect() async throws {
    let sink = RecordingLogSink()
    let session = PinnedSession(
      pinning: ServerTrustPinning(pinner: CertificatePinner(), log: sink.log(.network)),
      configuration: NetworkConfig.sessionConfiguration(userAgent: "Nyx-iOS/test"),
      log: sink.log(.network))
    defer { session.invalidate() }
    // Nothing listens on the discard port of the loopback interface
    let url = try #require(URL(string: "ws://127.0.0.1:9/ws"))

    let socket = session.connect(to: url)
    #expect(
      (socket as? URLSessionWebSocketTransport)?.maximumMessageSize
        == AppConstants.WebSocket.maxInboundFrameBytes)
    var events: [WebSocketEvent] = []
    for await event in socket.events { events.append(event) }

    #expect(events.count == 1)
    guard case .failed(let reason) = events.first else {
      Issue.record("expected a failure, got \(events)")
      return
    }
    #expect(reason.hasPrefix("connect: URLError"))
    #expect(!socket.send("frame"))
  }

  // MARK: - Sockets of the pinned session to a loopback server

  @Test("every frame the mediator sends before its close is reported, in order, before the close")
  func framesBeforePeerClose() async throws {
    let frames = (0..<200).map { "frame \($0)" }
    let server = try LoopbackWebSocketServer { peer in
      for frame in frames { peer.send(frame) }
      peer.close(code: 4000, reason: "bye")
    }
    let url = try await server.start()
    defer { server.stop() }
    let session = Self.loopbackSession()
    defer { session.invalidate() }

    let socket = session.connect(to: url)
    var events: [WebSocketEvent] = []
    for await event in socket.events { events.append(event) }

    #expect(events == [.opened] + frames.map { .text($0) } + [.closed(code: 4000, reason: "bye")])
    #expect(!socket.send("late"))
    // The task answers the mediator's close with one of its code
    #expect(await waitUntil { server.received == [.close(code: 4000, reason: "bye")] })
  }

  @Test("a socket whose reads are paused reports no frame until they go on, and then all, in order")
  func pausedReads() async throws {
    let frames = (0..<30).map { "frame \($0)" }
    let server = try LoopbackWebSocketServer { peer in
      for frame in frames { peer.send(frame) }
    }
    let url = try await server.start()
    defer { server.stop() }
    let session = Self.loopbackSession()
    defer { session.invalidate() }

    let socket = session.connect(to: url)
    socket.setReadPaused(true)
    let seen = OSAllocatedUnfairLock(initialState: [WebSocketEvent]())
    let reader = Task {
      for await event in socket.events {
        let count = seen.withLock { events in
          events.append(event)
          return events.count
        }
        if count == frames.count + 1 { break }
      }
    }
    // The mediator has sent everything by now, and nothing was asked of the connection
    #expect(await waitUntil { seen.withLock { $0 } == [.opened] })
    try await Task.sleep(for: .milliseconds(300))
    #expect(seen.withLock { $0 } == [.opened])

    socket.setReadPaused(false)
    await reader.value
    socket.cancel()

    #expect(seen.withLock { $0 } == [.opened] + frames.map { .text($0) })
  }

  @Test("the upgrade reply's Date is read once the socket is open, and its absence reads as none")
  func upgradeDate() async throws {
    let dated = try LoopbackWebSocketServer(upgradeDate: "Sun, 06 Nov 1994 08:49:37 GMT")
    let datedURL = try await dated.start()
    defer { dated.stop() }
    let plain = try LoopbackWebSocketServer()
    let plainURL = try await plain.start()
    defer { plain.stop() }
    let session = Self.loopbackSession()
    defer { session.invalidate() }

    let withDate = session.connect(to: datedURL)
    var datedEvents = withDate.events.makeAsyncIterator()
    let datedOpened = await datedEvents.next()
    let withoutDate = session.connect(to: plainURL)
    var plainEvents = withoutDate.events.makeAsyncIterator()
    let plainOpened = await plainEvents.next()
    let datedMillis = withDate.upgradeDateMillis
    let plainMillis = withoutDate.upgradeDateMillis
    withDate.cancel()
    withoutDate.cancel()

    #expect(datedOpened == .opened && plainOpened == .opened)
    #expect(datedMillis == 784_111_777_000)
    #expect(plainMillis == nil)
  }

  @Test("a close the app asks for goes out after the frames before it, and refuses later frames")
  func appClose() async throws {
    let server = try LoopbackWebSocketServer()
    let url = try await server.start()
    defer { server.stop() }
    let session = Self.loopbackSession()
    defer { session.invalidate() }
    let socket = session.connect(to: url)
    var events = socket.events.makeAsyncIterator()
    let opened = await events.next()

    let sentBefore = socket.send("before")
    socket.close(code: 1000, reason: "done")
    let sentAfter = socket.send("after")
    let rest = await Self.remaining(&events)

    #expect(opened == .opened)
    #expect(sentBefore && !sentAfter)
    #expect(rest == [.closed(code: 1000, reason: "done")])
    await server.waitForFrames(2)
    #expect(server.received == [.text("before"), .close(code: 1000, reason: "done")])
  }

  @Test("sends racing a close go out before the close frame or are refused; the end is the close")
  func sendsRacingClose() async throws {
    for round in 0..<20 {
      let server = try LoopbackWebSocketServer()
      let url = try await server.start()
      defer { server.stop() }
      let session = Self.loopbackSession()
      defer { session.invalidate() }
      let socket = session.connect(to: url)
      var events = socket.events.makeAsyncIterator()
      let opened = await events.next()

      let taken = await withTaskGroup(of: String?.self) { group in
        for index in 0..<40 {
          group.addTask {
            let frame = "round \(round) frame \(index)"
            return socket.send(frame) ? frame : nil
          }
        }
        group.addTask {
          socket.close(code: 1000, reason: "done")
          return nil
        }
        var taken: [String] = []
        for await frame in group {
          if let frame { taken.append(frame) }
        }
        return taken
      }
      let rest = await Self.remaining(&events)

      #expect(opened == .opened)
      #expect(rest == [.closed(code: 1000, reason: "done")], "round \(round)")
      #expect(
        await waitUntil { server.received.last == .close(code: 1000, reason: "done") },
        "round \(round): \(server.received) taken \(taken.count)")
      // Every frame `send` took, and only those, reached the mediator before the close frame
      #expect(server.receivedTexts.sorted() == taken.sorted(), "round \(round)")
      #expect(server.received.count == taken.count + 1, "round \(round)")
    }
  }

  @Test("a frame past the queue's limit is refused and closes the socket with 1001")
  func queueOverflow() async throws {
    let sink = RecordingLogSink()
    let server = try LoopbackWebSocketServer()
    let url = try await server.start()
    defer { server.stop() }
    let session = Self.loopbackSession()
    defer { session.invalidate() }
    let socket = session.connect(to: url) { task in
      URLSessionWebSocketTransport(task: task, maxQueuedBytes: 4, log: sink.log(.websocket))
    }
    var events = socket.events.makeAsyncIterator()
    let opened = await events.next()

    // Four bytes fit; five more pass the limit whether or not the four are written yet
    let fits = socket.send("1234")
    let overflows = socket.send("12345")
    let afterClose = socket.send("1")
    let rest = await Self.remaining(&events)

    #expect(opened == .opened)
    #expect(fits && !overflows && !afterClose)
    #expect(rest == [.closed(code: 1001, reason: "")])
    #expect(
      await waitUntil { server.received == [.text("1234"), .close(code: 1001, reason: "")] },
      "\(server.received)")
    #expect(sink.messages.contains("WebSocket send queue full - closing the socket"))
  }

  @Test("a mediator that answers no ping fails the socket at the next ping tick")
  func missedPong() async throws {
    let sink = RecordingLogSink()
    let clock = TestClock()
    let server = try LoopbackWebSocketServer(answersPings: false)
    let url = try await server.start()
    defer { server.stop() }
    let session = Self.loopbackSession()
    defer { session.invalidate() }
    let socket = session.connect(to: url) { task in
      URLSessionWebSocketTransport(
        task: task, clock: clock, pingInterval: .seconds(30), log: sink.log(.websocket))
    }
    var events = socket.events.makeAsyncIterator()
    let opened = await events.next()

    try #require(await clock.waitForSleepers(1))
    clock.advance(by: .seconds(30))
    let pinged = await waitUntil { server.received == [.ping] }
    try #require(await clock.waitForSleepers(1))
    clock.advance(by: .seconds(30))
    let rest = await Self.remaining(&events)

    let message = "sent ping but didn't receive pong within 30000ms (after 0 successful ping/pongs)"
    #expect(opened == .opened && pinged)
    #expect(rest == [.failed(reason: message)])
    // The failure is logged once it is reported
    #expect(await waitUntil { sink.messages.contains("WebSocket failed: \(message)") })
    #expect(!socket.send("late"))
  }

  @Test("a mediator that answers every ping keeps the socket open from tick to tick")
  func answeredPings() async throws {
    let clock = TestClock()
    let server = try LoopbackWebSocketServer(answersPings: true)
    let url = try await server.start()
    defer { server.stop() }
    let session = Self.loopbackSession()
    defer { session.invalidate() }
    let socket = session.connect(to: url) { task in
      URLSessionWebSocketTransport(task: task, clock: clock, pingInterval: .seconds(30))
    }
    var events = socket.events.makeAsyncIterator()
    let opened = await events.next()

    var pongs: [Bool] = []
    for tick in 1...3 {
      try #require(await clock.waitForSleepers(1))
      clock.advance(by: .seconds(30))
      pongs.append(await waitUntil { socket.receivedPongs == tick })
    }
    let stillOpen = socket.send("still open")
    socket.close(code: 1000, reason: "done")
    let rest = await Self.remaining(&events)

    #expect(opened == .opened)
    #expect(pongs == [true, true, true])
    #expect(stillOpen)
    #expect(rest == [.closed(code: 1000, reason: "done")])
  }

  // MARK: - Helpers

  /// A pinned session for the loopback server, which is plain `ws`, so no pin is checked.
  private static func loopbackSession() -> PinnedSession {
    let sink = RecordingLogSink()
    return PinnedSession(
      pinning: ServerTrustPinning(pinner: CertificatePinner(), log: sink.log(.network)),
      configuration: NetworkConfig.sessionConfiguration(userAgent: "Nyx-iOS/test"),
      log: sink.log(.network))
  }

  /// The events left on `events`, until the stream ends.
  private static func remaining(
    _ events: inout AsyncStream<WebSocketEvent>.Iterator
  ) async -> [WebSocketEvent] {
    var rest: [WebSocketEvent] = []
    while let event = await events.next() { rest.append(event) }
    return rest
  }
}
