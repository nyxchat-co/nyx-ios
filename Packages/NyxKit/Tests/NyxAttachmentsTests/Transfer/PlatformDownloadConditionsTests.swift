import NyxNetwork
import NyxTestSupport
import Testing
import os

@testable import NyxAttachments

/// The platform's download conditions and foreground starts, over the process lifecycle and the
/// network path the test drives. nyx-android has no test of `PlatformDownloadConditions` or
/// `AppForegroundStarts`; these are iOS's own, for the path's kinds (see `docs/parity.md`,
/// Platform differences, Download conditions).
@Suite(.timeLimit(.minutes(1)))
struct PlatformDownloadConditionsTests {
  private static func path(
    _ status: NetworkPathReading.Status, expensive: Bool = false, constrained: Bool = false,
    blocked: Bool = false
  ) -> NetworkPathReading {
    NetworkPathReading(
      status: status, isBlockedForThisApp: blocked, hasInterface: status != .unsatisfied,
      isExpensive: expensive, isConstrained: constrained)
  }

  @Test("should read no network until the path first reports, and the app as in the background")
  func startsWithNothing() {
    let paths = FakePathSource()
    let conditions = PlatformDownloadConditions(lifecycle: FakeProcessLifecycle(), paths: paths)

    #expect(conditions.network == .none)
    #expect(!conditions.foreground)
    #expect(paths.starts == 1)
  }

  @Test(
    "should read an expensive or constrained path as metered, and any other usable one as unmetered"
  )
  func readsTheKinds() {
    #expect(PlatformDownloadConditions.kindOf(nil) == .none)
    #expect(PlatformDownloadConditions.kindOf(Self.path(.unsatisfied)) == .none)
    #expect(PlatformDownloadConditions.kindOf(Self.path(.unsatisfied, blocked: true)) == .none)
    #expect(PlatformDownloadConditions.kindOf(Self.path(.satisfied)) == .unmetered)
    #expect(PlatformDownloadConditions.kindOf(Self.path(.requiresConnection)) == .unmetered)
    #expect(PlatformDownloadConditions.kindOf(Self.path(.satisfied, expensive: true)) == .metered)
    #expect(
      PlatformDownloadConditions.kindOf(Self.path(.satisfied, constrained: true)) == .metered)
    #expect(
      PlatformDownloadConditions.kindOf(Self.path(.requiresConnection, expensive: true))
        == .metered)
  }

  @Test("should follow the path's changes and the process's foreground")
  func followsChanges() async {
    // Given
    let lifecycle = FakeProcessLifecycle()
    let paths = FakePathSource(Self.path(.satisfied))
    let conditions = PlatformDownloadConditions(lifecycle: lifecycle, paths: paths)
    #expect(conditions.network == .unmetered)
    var networks = conditions.observeNetwork().makeAsyncIterator()
    var foregrounds = conditions.observeForeground().makeAsyncIterator()
    #expect(await networks.next() == .unmetered)
    #expect(await foregrounds.next() == false)

    // When - Wi-Fi gives way to cellular, then the network goes
    paths.change(to: Self.path(.satisfied, expensive: true))
    #expect(await networks.next() == .metered)
    paths.change(to: Self.path(.unsatisfied))
    #expect(await networks.next() == DownloadNetwork.none)

    // When - the app comes to the foreground, and leaves it
    lifecycle.foreground()
    #expect(await foregrounds.next() == true)
    #expect(conditions.foreground)
    lifecycle.background()
    #expect(await foregrounds.next() == false)
  }

  @Test("should stop the path monitor when the conditions are released")
  func stopsTheMonitor() {
    let paths = FakePathSource()
    var conditions: PlatformDownloadConditions? = PlatformDownloadConditions(
      lifecycle: FakeProcessLifecycle(), paths: paths)
    #expect(conditions != nil)

    conditions = nil

    #expect(paths.stops == 1)
  }

  @Test("should yield each return to the foreground, and once at the start when already in it")
  func yieldsStarts() async {
    // Given
    let lifecycle = FakeProcessLifecycle()
    let starts = AppForegroundStarts(lifecycle: lifecycle)
    #expect(!starts.isVisible())
    var first = starts.starts.makeAsyncIterator()

    // When
    lifecycle.foreground()

    // Then
    #expect(await first.next() != nil)
    #expect(starts.isVisible())

    // When - a reader that comes while the app is in the foreground
    var second = starts.starts.makeAsyncIterator()

    // Then - a start at once; and the next return reaches both
    #expect(await second.next() != nil)
    lifecycle.background()
    #expect(!starts.isVisible())
    lifecycle.foreground()
    #expect(await first.next() != nil)
    #expect(await second.next() != nil)
  }

  @Test("should yield each time the app leaves the foreground, and not at the start")
  func yieldsStops() async {
    // Given - a reader of the stops while the app is in the foreground
    let lifecycle = FakeProcessLifecycle()
    let starts = AppForegroundStarts(lifecycle: lifecycle)
    lifecycle.foreground()
    var stops = starts.stops.makeAsyncIterator()
    var visits = starts.starts.makeAsyncIterator()

    // When - the app leaves the foreground, comes back and leaves again
    lifecycle.background()
    #expect(await stops.next() != nil)
    lifecycle.foreground()
    #expect(await visits.next() != nil)
    lifecycle.background()

    // Then - each leave reached the reader, and the start never did
    #expect(await stops.next() != nil)
    #expect(!starts.isVisible())
  }

  @Test("should not yield a stop for a background report when the app was not in the foreground")
  func noStopWithoutAStart() async {
    // Given
    let lifecycle = FakeProcessLifecycle()
    let starts = AppForegroundStarts(lifecycle: lifecycle)
    let stops = starts.stops
    let count = OSAllocatedUnfairLock(initialState: 0)
    let reader = Task { for await _ in stops { count.withLock { $0 += 1 } } }
    defer { reader.cancel() }

    // When - a background report with no visit before it, then a visit and its leave
    lifecycle.background()
    lifecycle.foreground()
    lifecycle.background()
    #expect(await waitUntil { count.withLock { $0 } == 1 })
    lifecycle.background()
    try? await Task.sleep(for: .milliseconds(100))

    // Then - one stop, for the one visit
    #expect(count.withLock { $0 } == 1)
  }
}
