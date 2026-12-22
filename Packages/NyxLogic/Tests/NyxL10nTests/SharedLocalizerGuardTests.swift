import Foundation
import NyxLogicTestSupport
import Testing
import os

/// Pins the guard of the tests that set the shared localizer and the app group's language, which
/// one process runs in parallel under `swift test`.
struct SharedLocalizerGuardTests {
  @Test("should run no two exclusive bodies at the same time")
  func bodiesDoNotOverlap() {
    let running = OSAllocatedUnfairLock(initialState: 0)
    let overlaps = OSAllocatedUnfairLock(initialState: 0)

    DispatchQueue.concurrentPerform(iterations: 16) { _ in
      SharedLocalizerGuard.exclusive {
        let now = running.withLock { count in
          count += 1
          return count
        }
        if now > 1 {
          overlaps.withLock { $0 += 1 }
        }
        Thread.sleep(forTimeInterval: 0.005)
        running.withLock { $0 -= 1 }
      }
    }

    #expect(overlaps.withLock { $0 } == 0)
  }

  @Test("should release the guard when a body throws")
  func releasesOnThrow() {
    #expect(throws: TestFailure("boom")) {
      try SharedLocalizerGuard.exclusive { throw TestFailure("boom") }
    }

    #expect(SharedLocalizerGuard.exclusive { 7 } == 7)
  }
}
