import NyxLogicTestSupport
import Testing
import os

@testable import NyxDomain

/// `ObserveConnectionIndicatorUseCase`: the socket decides, the system's network status only picks
/// the wording, a short outage never shows, and nothing shows without an open session.
/// nyx-android's `ObserveConnectionIndicatorUseCaseTest`.
@Suite(.timeLimit(.minutes(1)))
struct ObserveConnectionIndicatorUseCaseTests {
  private static let delay = Duration.seconds(3)

  private let socket = FakeWebSocketRepository(connected: true)
  private let network = FakeNetworkConnectivityRepository()
  private let session = StateCell(true)
  private let superseded = FakeSuperseded()
  private let torNotice = StateCell<MainTorNotice?>(nil)
  private let clock = TestClock()
  private let seen = OSAllocatedUnfairLock<[ConnectionIndicator]>(initialState: [])

  /// Starts reading the strip into `seen` and waits for its first word.
  private func collect(dialling: Bool = true) async -> Task<Void, Never> {
    socket.isDialling = dialling
    let useCase = ObserveConnectionIndicatorUseCase(
      webSocketRepository: socket, networkConnectivityRepository: network,
      observeSessionOpen: { [session] in session.observe() },
      accountSupersededRepository: superseded,
      observeMainTorNotice: { [torNotice] in torNotice.observe() }, clock: clock)
    let seen = seen
    let reading = Task {
      for await indicator in useCase(showAfter: Self.delay) {
        seen.withLock { $0.append(indicator) }
      }
    }
    #expect(await waitUntil { !seen.withLock { $0 }.isEmpty })
    return reading
  }

  private var words: [ConnectionIndicator] { seen.withLock { $0 } }

  /// Lets the readers of the states take what they were handed. The yields are not enough on a
  /// busy machine, where a reader waits for a thread: the short sleep gives it one.
  private func settle() async {
    for _ in 0..<20 { await Task.yield() }
    try? await Task.sleep(for: .milliseconds(50))
  }

  @Test("should show nothing while the socket is authenticated, whatever the system says")
  func authenticatedSocket() async {
    network.setStatus(.noConnection)
    let reading = await collect()

    await settle()

    #expect(words == [.hidden])
    #expect(clock.sleepRequestCount == 0)
    reading.cancel()
  }

  @Test("should show nothing on a phone whose account moved, since no connection is coming")
  func superseded() async {
    socket.connected = false
    superseded.markSuperseded()
    let reading = await collect()

    await settle()

    #expect(words == [.hidden])
    #expect(clock.sleepRequestCount == 0)
    reading.cancel()
  }

  @Test("should show nothing without an open session, the socket being down on purpose")
  func sessionClosed() async {
    session.value = false
    socket.connected = false
    let reading = await collect()

    await settle()

    #expect(words == [.hidden])
    #expect(clock.sleepRequestCount == 0)
    reading.cancel()
  }

  @Test("should not flash the strip for a drop shorter than the delay")
  func shortDrop() async {
    let reading = await collect()

    socket.connected = false
    #expect(await clock.waitForSleepers(1))
    clock.advance(by: Self.delay - .milliseconds(1))
    socket.connected = true
    await settle()
    clock.advance(by: Self.delay * 10)
    await settle()

    #expect(words == [.hidden])
    reading.cancel()
  }

  @Test("should say Connecting after an unbroken outage while the system reports a network")
  func connecting() async {
    let reading = await collect()

    socket.connected = false
    #expect(await clock.waitForSleepers(1))
    clock.advance(by: Self.delay - .milliseconds(1))
    await settle()
    #expect(words == [.hidden])
    clock.advance(by: .milliseconds(1))

    #expect(await waitUntil { words == [.hidden, .connecting] })
    reading.cancel()
  }

  @Test("should show nothing while the socket is down on purpose, but a missing network")
  func socketDownOnPurpose() async {
    let reading = await collect(dialling: false)

    socket.connected = false
    await settle()
    #expect(words == [.hidden])
    #expect(clock.sleepRequestCount == 0)

    network.setStatus(.noConnection)
    #expect(await clock.waitForSleepers(1))
    clock.advance(by: Self.delay)
    #expect(await waitUntil { words == [.hidden, .waitingForNetwork] })

    network.setStatus(.connected)
    #expect(await waitUntil { words == [.hidden, .waitingForNetwork, .hidden] })
    reading.cancel()
  }

  @Test("should say Waiting for network when the system reports none, then Connecting at once")
  func wordingFollowsNetwork() async {
    network.setStatus(.noConnection)
    let reading = await collect()

    socket.connected = false
    #expect(await clock.waitForSleepers(1))
    clock.advance(by: Self.delay)
    #expect(await waitUntil { words.last == .waitingForNetwork })

    // The network is back and the socket is not yet: the wording changes without a second delay
    network.setStatus(.connected)

    #expect(await waitUntil { words == [.hidden, .waitingForNetwork, .connecting] })
    reading.cancel()
  }

  @Test("should count the delay from the start of the outage, not from a change of wording")
  func wordingChangeKeepsTheDelay() async {
    let reading = await collect()
    socket.connected = false
    #expect(await clock.waitForSleepers(1))
    clock.advance(by: .seconds(2))

    network.setStatus(.noConnection)
    await settle()
    clock.advance(by: .seconds(1))

    #expect(await waitUntil { words == [.hidden, .waitingForNetwork] })
    reading.cancel()
  }

  @Test("should not hold back the words of a wait for Tor, which was waited for already")
  func torWordsAtOnce() async {
    torNotice.value = .quiet
    let reading = await collect()
    socket.connected = false
    #expect(await clock.waitForSleepers(1))
    await settle()
    #expect(words == [.hidden])

    // The debt has passed the quiet: nothing more is waited for
    torNotice.value = .connecting
    #expect(await waitUntil { words == [.hidden, .connecting] })

    socket.connected = true
    #expect(await waitUntil { words.last == .hidden })
    torNotice.value = .stalled
    network.setStatus(.noConnection)
    // Each state has its own reader: a drop read before the missing network says "Connecting…" at once
    await settle()
    socket.connected = false
    #expect(await clock.waitForSleepers(1))
    await settle()
    #expect(words.last == .hidden)
    clock.advance(by: Self.delay)
    #expect(await waitUntil { words.last == .waitingForNetwork })
    reading.cancel()
  }

  @Test("should hide the strip the moment the socket authenticates")
  func hidesOnRecovery() async {
    let reading = await collect()
    socket.connected = false
    #expect(await clock.waitForSleepers(1))
    clock.advance(by: Self.delay)
    #expect(await waitUntil { words.last == .connecting })

    socket.connected = true

    #expect(await waitUntil { words.last == .hidden })
    reading.cancel()
  }

  @Test("should count the delay again for an outage that follows a recovery")
  func delayAgain() async {
    let reading = await collect()
    socket.connected = false
    #expect(await clock.waitForSleepers(1))
    clock.advance(by: Self.delay)
    #expect(await waitUntil { words.last == .connecting })
    socket.connected = true
    #expect(await waitUntil { words.last == .hidden })

    socket.connected = false
    #expect(await clock.waitForSleepers(1))
    clock.advance(by: Self.delay - .milliseconds(1))
    await settle()

    #expect(words.last == .hidden)
    reading.cancel()
  }
}
