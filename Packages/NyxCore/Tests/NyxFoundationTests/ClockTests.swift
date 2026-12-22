import Foundation
import Testing

@testable import NyxFoundation

/// `SystemClock` and `ManualClock`.
struct ClockTests {
  @Test("reads the monotonic clock from ContinuousClock and the wall clock from Date")
  func systemClockReadsDeviceClocks() async throws {
    let clock = SystemClock()

    let continuousBefore = ContinuousClock.now
    let wallBefore = Date()
    let monotonic = clock.monotonicNow
    let wall = clock.wallNow
    try await Task.sleep(for: .milliseconds(20))
    let later = clock.monotonicNow
    let continuousAfter = ContinuousClock.now

    #expect(continuousBefore <= monotonic && monotonic <= later && later <= continuousAfter)
    #expect(later - monotonic >= .milliseconds(20))
    #expect(wall >= wallBefore && wall <= Date())
  }

  @Test("gives the wall clock in milliseconds since 1970, rounded down")
  func currentTimeMillis() {
    #expect(
      ManualClock(wall: Date(timeIntervalSince1970: 1_700_000_000.1239)).currentTimeMillis
        == 1_700_000_000_123)
    #expect(ManualClock(wallMillis: 1_730_000_000_000).currentTimeMillis == 1_730_000_000_000)
    #expect(ManualClock(wall: Date(timeIntervalSince1970: 0)).currentTimeMillis == 0)
  }

  @Test("moves both clocks only when told, and the wall clock alone when it is set")
  func manualClockMovesWhenTold() {
    let start = ContinuousClock.now
    let clock = ManualClock(monotonic: start, wallMillis: 1_000)

    #expect(clock.monotonicNow == start)
    #expect(clock.currentTimeMillis == 1_000)

    clock.advance(by: .milliseconds(1_500))
    #expect(clock.monotonicNow == start + .milliseconds(1_500))
    #expect(clock.currentTimeMillis == 2_500)

    // A user winding the wall clock back does not move the monotonic one
    clock.setWall(Date(timeIntervalSince1970: 0))
    #expect(clock.monotonicNow == start + .milliseconds(1_500))
    #expect(clock.currentTimeMillis == 0)
  }

  @Test("converts a duration to whole milliseconds, rounded toward zero, and to seconds")
  func durationConversions() {
    #expect((Duration.milliseconds(1_234) + .microseconds(999)).wholeMilliseconds == 1_234)
    #expect((Duration.milliseconds(-1_234) - .microseconds(999)).wholeMilliseconds == -1_234)
    #expect(Duration.seconds(30 * 24 * 60 * 60).wholeMilliseconds == 2_592_000_000)
    #expect(Duration.milliseconds(1_500).timeInterval == 1.5)
    #expect(Duration.milliseconds(-250).timeInterval == -0.25)
  }
}
