import Foundation
import Testing

@testable import NyxCall

struct RemoteFrameWatchdogTests {
  @Test("remote video is live from a frame until a second passes without the next one")
  func liveUntilASecondOfSilence() {
    let clock = FakeClock()
    let watchdog = RemoteFrameWatchdog(now: { clock.time })

    #expect(!watchdog.isLive)
    watchdog.frameArrived()
    clock.time = 0.9
    #expect(watchdog.isLive)
    clock.time = 1.0
    #expect(!watchdog.isLive)
    watchdog.frameArrived()
    #expect(watchdog.isLive)
  }
}

private final class FakeClock: @unchecked Sendable {
  var time: TimeInterval = 0
}
