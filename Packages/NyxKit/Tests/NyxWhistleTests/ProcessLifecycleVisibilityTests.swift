import Foundation
import NyxNetwork
import NyxTestSupport
import Testing
import os

@testable import NyxWhistle

/// `ProcessLifecycleVisibility`: whether the app is on screen, and a stream for each return and each
/// departure, which the whistle links follow.
@Suite(.timeLimit(.minutes(1)))
struct ProcessLifecycleVisibilityTests {
  /// A lifecycle a test moves.
  final class Lifecycle: ProcessLifecycle {
    private let observer = OSAllocatedUnfairLock<(@Sendable (Bool) -> Void)?>(initialState: nil)

    func observe(_ onChange: @escaping @Sendable (Bool) -> Void) {
      observer.withLock { $0 = onChange }
    }

    func report(_ inForeground: Bool) { observer.withLock { $0 }?(inForeground) }
  }

  @Test("it is not visible until the lifecycle says the app is in the foreground")
  func visibleFollowsTheLifecycle() {
    let lifecycle = Lifecycle()
    let visibility = ProcessLifecycleVisibility(lifecycle: lifecycle)
    #expect(!visibility.isVisible())

    lifecycle.report(true)
    #expect(visibility.isVisible())

    lifecycle.report(false)
    #expect(!visibility.isVisible())
  }

  @Test("each return yields one start and each departure one stop, and a repeat yields nothing")
  func eventsAreChangesOnly() async {
    let lifecycle = Lifecycle()
    let visibility = ProcessLifecycleVisibility(lifecycle: lifecycle)
    let starts = Recorded<Int>()
    let stops = Recorded<Int>()
    let startStream = visibility.starts
    let stopStream = visibility.stops
    let startTask = Task { for await _ in startStream { starts.append(1) } }
    let stopTask = Task { for await _ in stopStream { stops.append(1) } }
    defer {
      startTask.cancel()
      stopTask.cancel()
    }

    lifecycle.report(true)
    lifecycle.report(true)
    #expect(await waitUntil { starts.values.count == 1 })
    lifecycle.report(false)
    lifecycle.report(false)
    #expect(await waitUntil { stops.values.count == 1 })
    lifecycle.report(true)
    #expect(await waitUntil { starts.values.count == 2 })

    #expect(starts.values.count == 2)
    #expect(stops.values.count == 1)
  }

  @Test("a stream made later sees only what comes after it")
  func lateStreamSeesNoPast() async {
    let lifecycle = Lifecycle()
    let visibility = ProcessLifecycleVisibility(lifecycle: lifecycle)
    lifecycle.report(true)

    let seen = Recorded<Int>()
    let stream = visibility.starts
    let task = Task { for await _ in stream { seen.append(1) } }
    defer { task.cancel() }
    lifecycle.report(false)
    lifecycle.report(true)

    #expect(await waitUntil { seen.values.count == 1 })
    #expect(seen.values.count == 1)
  }
}
