import Foundation
import Network
import NyxDomain
import NyxTestSupport
import Testing
import os

@testable import NyxNetwork

/// `NetworkConnectivityRepositoryImpl`: a path the system withholds from this app in the
/// background is not "no internet", a block that holds in the foreground past the grace is, and
/// the status is derived again as the process returns to the foreground. The port of nyx-android's
/// `NetworkConnectivityRepositoryImplTest`.
///
/// The path is a fake whose reading each test sets, as the system reports it to this app; Android's
/// network callbacks are its reported changes: a block of the active network reads `.blocked`, its
/// loss `.noNetwork`, a capability change a change with the same path. The process lifecycle is a fake
/// the test drives, and the debounce and the grace run on a `TestClock`, stepped as
/// kotlinx-coroutines-test steps virtual time. Every path here is validated unless a test says
/// otherwise, so no check falls back to the HTTP request.
@Suite(.timeLimit(.minutes(1)))
struct NetworkConnectivityRepositoryImplTests {
  /// A VPN the system reports satisfied, over its tunnel.
  static let validatedVPN = NetworkPathReading(
    status: .satisfied, reason: .notAvailable, interfaces: [.other, .wifi])

  /// The repository, its fakes and a driver of its virtual time.
  final class Harness: Sendable {
    let paths: FakePathSource
    let lifecycle = FakeProcessLifecycle()
    let reachability = FakeReachability()
    let clock = TestClock()
    let sink = RecordingLogSink()
    let changes = OSAllocatedUnfairLock(initialState: [(at: Duration, status: NetworkStatus)]())
    let repository: NetworkConnectivityRepositoryImpl

    init(_ path: NetworkPathReading?) {
      paths = FakePathSource(path)
      repository = NetworkConnectivityRepositoryImpl(
        paths: paths, lifecycle: lifecycle, reachability: reachability, clock: clock,
        log: sink.log(.network),
        onStatusChange: { [clock, changes] status in
          changes.withLock { $0.append((clock.now.offset, status)) }
        })
    }

    /// The status changes since `reset()`, with their virtual times.
    var recorded: [(at: Duration, status: NetworkStatus)] { changes.withLock { $0 } }

    func resetRecorded() { changes.withLock { $0 = [] } }

    /// Waits until every task of the repository is parked on the clock or done: what is due now
    /// has run, as `runCurrent()` runs it.
    func runCurrent(sourceLocation: SourceLocation = #_sourceLocation) async throws {
      try #require(
        await waitUntil { self.repository.liveTaskCount == self.clock.sleeperCount },
        "the repository did not settle", sourceLocation: sourceLocation)
    }

    /// Moves virtual time forward by `duration`, running every task due on the way at its time.
    func advanceTime(
      by duration: Duration,
      sourceLocation: SourceLocation = #_sourceLocation
    ) async throws {
      let target = clock.now.advanced(by: duration)
      try await runCurrent(sourceLocation: sourceLocation)
      while let next = clock.nextDeadline, next <= target {
        clock.advance(to: next)
        try await runCurrent(sourceLocation: sourceLocation)
      }
      clock.advance(to: target)
      try await runCurrent(sourceLocation: sourceLocation)
    }

    /// Runs every task, moving virtual time to each one's deadline, until none is left.
    func advanceUntilIdle(sourceLocation: SourceLocation = #_sourceLocation) async throws {
      try await runCurrent(sourceLocation: sourceLocation)
      while let next = clock.nextDeadline {
        clock.advance(to: next)
        try await runCurrent(sourceLocation: sourceLocation)
      }
    }

    func expectStatus(
      _ expected: NetworkStatus,
      sourceLocation: SourceLocation = #_sourceLocation
    ) {
      #expect(repository.networkStatus == expected, sourceLocation: sourceLocation)
      #expect(
        repository.isConnected == (expected == .connected), sourceLocation: sourceLocation)
    }
  }

  @Test("the repository observes the process lifecycle")
  func observesLifecycle() {
    let harness = Harness(.validatedWifi)

    #expect(harness.lifecycle.observerCount == 1)
  }

  @Test(
    "a check while the system blocks the backgrounded app leaves the status instead of reporting no connection"
  )
  func backgroundBlockLeavesStatus() async throws {
    // Given - online on validated Wi-Fi, and the app in the background
    let harness = Harness(.validatedWifi)
    harness.lifecycle.background()
    try await harness.advanceUntilIdle()
    harness.expectStatus(.connected)

    // When - the system blocks the backgrounded app, and the path changes again
    harness.paths.change(to: .blocked)
    harness.paths.reportChange()
    try await harness.advanceUntilIdle()

    // Then - the device is online, only not for this app right now
    harness.expectStatus(.connected)
  }

  @Test("losing a network that was blocked for the app reports no connection")
  func losingBlockedNetwork() async throws {
    // Given - online, then blocked in the background
    let harness = Harness(.validatedWifi)
    harness.lifecycle.background()
    try await harness.advanceUntilIdle()
    harness.paths.change(to: .blocked)
    try await harness.advanceUntilIdle()
    harness.expectStatus(.connected)

    // When - the network itself goes away
    harness.paths.change(to: .noNetwork)
    try await harness.advanceUntilIdle()

    // Then
    harness.expectStatus(.noConnection)
  }

  @Test("no network with nothing blocked still reports no connection")
  func noNetworkAtAll() async throws {
    let harness = Harness(.noNetwork)
    try await harness.advanceUntilIdle()

    harness.expectStatus(.noConnection)
  }

  @Test("the return to the foreground derives the status at once")
  func foregroundDerivesAtOnce() async throws {
    // Given - a status of no connection, derived while the app was away, and a path that has
    // become usable since without a change that checks again
    let harness = Harness(.noNetwork)
    try await harness.advanceUntilIdle()
    harness.expectStatus(.noConnection)
    harness.paths.set(.validatedWifi)

    // When - the process returns to the foreground
    let returnedAt = harness.clock.now
    harness.lifecycle.foreground()
    try await harness.runCurrent()

    // Then - the banner's status is right with no debounce
    #expect(harness.clock.now == returnedAt)
    harness.expectStatus(.connected)
  }

  @Test("a status of no connection derived just before the block is corrected when the block lifts")
  func noConnectionCorrectedWhenBlockLifts() async throws {
    // Given - no connection derived in the background, then a block, which leaves that status
    let harness = Harness(.noNetwork)
    harness.lifecycle.background()
    try await harness.advanceUntilIdle()
    harness.paths.change(to: .blocked)
    try await harness.advanceUntilIdle()
    harness.expectStatus(.noConnection)

    // When - the process returns to the foreground a moment before the block lifts
    harness.lifecycle.foreground()
    try await harness.runCurrent()

    // Then - still blocked, and within the grace, so the status is left alone
    harness.expectStatus(.noConnection)

    // When - the block lifts
    harness.paths.change(to: .validatedWifi)
    try await harness.advanceUntilIdle()

    // Then
    harness.expectStatus(.connected)
  }

  @Test("a block that holds in the foreground reports no connection once the grace ends")
  func foregroundBlockHolds() async throws {
    // Given - online and in the foreground
    let harness = Harness(.validatedWifi)
    harness.lifecycle.foreground()
    try await harness.advanceUntilIdle()
    harness.expectStatus(.connected)

    // When - the system blocks the app while the user looks on, as a VPN its traffic must take
    // that is down does, and the block holds
    harness.paths.change(to: .blocked)

    // Then - through the 1 s debounce and the 3 s grace the status is left alone
    try await harness.advanceTime(by: .milliseconds(3_999))
    harness.expectStatus(.connected)

    // ...and once the grace ends the banner's status is no connection
    try await harness.advanceTime(by: .milliseconds(2))
    harness.expectStatus(.noConnection)
  }

  @Test(
    "a block that holds in the foreground reports no connection once the grace ends however often the path changes"
  )
  func foregroundBlockHoldsThroughChanges() async throws {
    // Given - online and in the foreground, with every status change recorded with its time
    let harness = Harness(.validatedWifi)
    harness.lifecycle.foreground()
    try await harness.advanceUntilIdle()
    harness.expectStatus(.connected)
    harness.resetRecorded()

    // When - the system blocks the app and the block holds, while the path reports a change
    // every 2 s for 20 s
    let blockedAt = harness.clock.now.offset
    harness.paths.change(to: .blocked)
    for _ in 0..<10 {
      try await harness.advanceTime(by: .seconds(2))
      harness.paths.reportChange()
    }
    try await harness.advanceUntilIdle()

    // Then - the changes did not restart the grace: the status changed once, to no connection,
    // after the 1 s debounce and the 3 s grace, and stayed there
    let recorded = harness.recorded
    #expect(recorded.map { $0.at } == [blockedAt + .milliseconds(4_000)])
    #expect(recorded.map { $0.status } == [.noConnection])
    harness.expectStatus(.noConnection)
  }

  @Test(
    "the return to the foreground while a block holds reports no connection once the grace ends")
  func foregroundReturnWhileBlocked() async throws {
    // Given - online, then blocked while in the background, which leaves the status alone
    let harness = Harness(.validatedWifi)
    harness.lifecycle.background()
    try await harness.advanceUntilIdle()
    harness.paths.change(to: .blocked)
    try await harness.advanceUntilIdle()
    harness.expectStatus(.connected)

    // When - the process returns to the foreground and the block does not lift
    harness.lifecycle.foreground()

    // Then - within the 3 s grace the status is left alone
    try await harness.advanceTime(by: .milliseconds(2_999))
    harness.expectStatus(.connected)

    // ...and after it the status is no connection
    try await harness.advanceUntilIdle()
    harness.expectStatus(.noConnection)
  }

  @Test(
    "a block that lifts within the grace after the return to the foreground never reports no connection"
  )
  func blockLiftsWithinGrace() async throws {
    // Given - online, then blocked while in the background
    let harness = Harness(.validatedWifi)
    harness.lifecycle.background()
    try await harness.advanceUntilIdle()
    harness.paths.change(to: .blocked)
    try await harness.advanceUntilIdle()
    harness.resetRecorded()
    var statuses = harness.repository.observeNetworkStatus().makeAsyncIterator()

    // When - the process returns to the foreground, and the block lifts a second later
    harness.lifecycle.foreground()
    try await harness.advanceTime(by: .seconds(1))
    harness.paths.change(to: .validatedWifi)
    try await harness.advanceUntilIdle()

    // Then - the banner never showed
    #expect(harness.recorded.isEmpty)
    #expect(await statuses.next() == .connected)
    harness.expectStatus(.connected)
  }

  @Test("a block that holds when the app leaves the foreground within the grace leaves the status")
  func leavesForegroundWithinGrace() async throws {
    // Given - online and in the foreground, and then blocked
    let harness = Harness(.validatedWifi)
    harness.lifecycle.foreground()
    try await harness.advanceUntilIdle()
    harness.paths.change(to: .blocked)
    try await harness.advanceTime(by: .seconds(2))

    // When - the process leaves the foreground before the grace ends
    harness.lifecycle.background()
    try await harness.advanceUntilIdle()

    // Then - the block is now the backgrounded app's, which is not what the banner is about
    harness.expectStatus(.connected)
  }

  @Test("a VPN coming back clears no connection once the debounce ends")
  func vpnComesBack() async throws {
    // Given - in the foreground with a VPN the app's traffic must take that is down: the system
    // withholds the path from the app, and the block holds past the grace, which reports no
    // connection
    let harness = Harness(.blocked)
    harness.lifecycle.foreground()
    harness.paths.reportChange()
    harness.paths.reportChange()
    try await harness.advanceUntilIdle()
    harness.expectStatus(.noConnection)

    // When - the VPN comes back as the app's validated path
    harness.paths.change(to: Self.validatedVPN)

    // Then - within the 1 s debounce the status is left as it was
    try await harness.advanceTime(by: .milliseconds(999))
    harness.expectStatus(.noConnection)

    // ...and once it ends the banner's status is connected
    try await harness.advanceTime(by: .milliseconds(2))
    harness.expectStatus(.connected)
  }

  @Test(
    "losing the VPN the app's traffic must take, in the foreground, reports no connection once the grace ends"
  )
  func vpnLostInForeground() async throws {
    // Given - in the foreground on the VPN
    let harness = Harness(Self.validatedVPN)
    harness.lifecycle.foreground()
    harness.paths.reportChange()
    harness.paths.reportChange()
    try await harness.advanceUntilIdle()
    harness.expectStatus(.connected)

    // When - the VPN goes down, which leaves the app no path
    harness.paths.change(
      to: NetworkPathReading(status: .unsatisfied, reason: .vpnInactive, interfaces: [.wifi]))

    // Then - through the 1 s debounce and the 3 s grace the status is left alone
    try await harness.advanceTime(by: .milliseconds(3_999))
    harness.expectStatus(.connected)

    // ...and once the grace ends the banner's status is no connection
    try await harness.advanceTime(by: .milliseconds(2))
    harness.expectStatus(.noConnection)
  }

  // MARK: - The iOS path and the HTTP fallback

  @Test("a path the system neither validates nor reports down falls back to the HTTP request")
  func httpFallback() async throws {
    let harness = Harness(.unvalidated)
    harness.reachability.reachable(false)
    try await harness.advanceUntilIdle()
    harness.expectStatus(.poorConnection)
    #expect(harness.reachability.requests == 1)

    harness.reachability.reachable(true)
    harness.paths.reportChange()
    try await harness.advanceUntilIdle()
    harness.expectStatus(.connected)
    #expect(harness.reachability.requests == 2)

    harness.paths.change(to: .validatedWifi)
    try await harness.advanceUntilIdle()
    #expect(harness.reachability.requests == 2)
  }

  @Test("a newer change replaces a check still waiting for its debounce")
  func debounce() async throws {
    let harness = Harness(.unvalidated)
    try await harness.runCurrent()
    try await harness.advanceTime(by: .milliseconds(500))
    harness.paths.reportChange()
    try await harness.advanceTime(by: .milliseconds(999))
    #expect(harness.reachability.requests == 0)

    try await harness.advanceTime(by: .milliseconds(1))
    #expect(harness.reachability.requests == 1)
    try await harness.advanceUntilIdle()
    #expect(harness.reachability.requests == 1)
  }

  @Test("a check before the first path is known leaves the status as it was")
  func unknownPath() async throws {
    let harness = Harness(nil)
    try await harness.advanceUntilIdle()

    harness.expectStatus(.connected)
    #expect(harness.reachability.requests == 0)
  }

  @Test("the streams start with the current value and yield every change")
  func streams() async throws {
    let harness = Harness(.validatedWifi)
    var statuses = harness.repository.observeNetworkStatus().makeAsyncIterator()
    var connected = harness.repository.observeIsConnected().makeAsyncIterator()

    harness.paths.change(to: .noNetwork)
    try await harness.advanceUntilIdle()
    harness.paths.change(to: .unvalidated)
    harness.reachability.reachable(false)
    try await harness.advanceUntilIdle()

    #expect(await statuses.next() == .connected)
    #expect(await statuses.next() == .noConnection)
    #expect(await statuses.next() == .poorConnection)
    #expect(await connected.next() == true)
    #expect(await connected.next() == false)
  }

  @Test("monitoring starts as the repository is built, once, and stops once")
  func monitoring() async throws {
    let harness = Harness(.validatedWifi)
    #expect(harness.paths.starts == 1)

    try await harness.repository.startMonitoring()
    #expect(harness.paths.starts == 1)

    try await harness.repository.stopMonitoring()
    try await harness.repository.stopMonitoring()
    #expect(harness.paths.stops == 1)

    try await harness.repository.startMonitoring()
    #expect(harness.paths.starts == 2)
  }

  @Test("the log names no network and no address")
  func logs() async throws {
    let harness = Harness(.unvalidated)
    harness.reachability.reachable(false)
    harness.lifecycle.foreground()
    harness.paths.change(to: .blocked)
    try await harness.advanceUntilIdle()

    #expect(!harness.sink.messages.isEmpty)
    for line in harness.sink.messages {
      #expect(!line.contains("google"), "\(line)")
      #expect(!line.contains("http"), "\(line)")
    }
  }

  // MARK: - NetworkPathReading

  @Test("a path's reading: its status, a block for this app, and an interface other than loopback")
  func pathReading() {
    typealias Reading = NetworkPathReading
    let wifi = Reading(status: .satisfied, reason: .notAvailable, interfaces: [.wifi])
    #expect(wifi == Reading(status: .satisfied, isBlockedForThisApp: false, hasInterface: true))
    #expect(wifi.isValidated)
    // A VPN's tunnel is an interface of type other
    #expect(Reading(status: .satisfied, reason: .notAvailable, interfaces: [.other]).hasInterface)
    #expect(
      Reading(status: .satisfied, reason: .notAvailable, interfaces: [.wiredEthernet]).hasInterface)
    #expect(
      Reading(status: .satisfied, reason: .notAvailable, interfaces: [.cellular]).hasInterface)
    #expect(
      !Reading(status: .satisfied, reason: .notAvailable, interfaces: [.loopback]).hasInterface)

    let onDemand = Reading(status: .requiresConnection, reason: .notAvailable, interfaces: [.wifi])
    #expect(onDemand.status == .requiresConnection)
    #expect(onDemand.hasInterface)
    #expect(!onDemand.isValidated)

    let none = Reading(status: .unsatisfied, reason: .notAvailable, interfaces: [.wifi])
    #expect(none == Reading(status: .unsatisfied, isBlockedForThisApp: false, hasInterface: false))

    for reason in [
      NWPath.UnsatisfiedReason.cellularDenied, .wifiDenied, .localNetworkDenied, .vpnInactive,
    ] {
      let blocked = Reading(status: .unsatisfied, reason: reason, interfaces: [.cellular])
      #expect(blocked.isBlockedForThisApp, "\(reason)")
      #expect(!blocked.hasInterface, "\(reason)")
    }
    // A reason on a usable path blocks nothing
    #expect(
      !Reading(status: .satisfied, reason: .cellularDenied, interfaces: [.wifi]).isBlockedForThisApp
    )
  }
}
