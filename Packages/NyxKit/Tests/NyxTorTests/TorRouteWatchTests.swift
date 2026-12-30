import Testing

@testable import NyxTor

/// `TorRouteWatch`: when an attempt on a route is judged blocked.
@Suite
struct TorRouteWatchTests {
  /// An attempt that a test lets time pass on.
  private final class Attempt {
    var watch: TorRouteWatch

    init(
      _ route: TorBridgeSetting, patience: Int = 1, status: TorStatus = .bootstrapping(percent: 0)
    ) {
      watch = TorRouteWatch(route: route, patience: patience)
      watch.onStatus(status)
    }

    func blocked(afterSeconds seconds: Int64) -> Bool {
      watch.tick(elapsedMs: seconds * 1000, online: true, asleep: false)
      return watch.isBlocked
    }
  }

  @Test(
    "no progress is blocked at the route's window",
    arguments: [
      (TorBridgeSetting.none, Int64(39), false), (.none, 40, true),
      (
        .webtunnel(try! .parse("webtunnel 192.0.2.1:443 " + String(repeating: "A", count: 40))), 74,
        false
      ),
      (
        .webtunnel(try! .parse("webtunnel 192.0.2.1:443 " + String(repeating: "A", count: 40))), 75,
        true
      ),
      (.snowflake, 119, false), (.snowflake, 120, true),
    ])
  func noProgress(route: TorBridgeSetting, seconds: Int64, expected: Bool) {
    let attempt = Attempt(route)

    #expect(attempt.blocked(afterSeconds: seconds) == expected)
  }

  @Test("coming back online on the same network opens a new window and keeps patience")
  func onlineAgainOpensWindow() {
    let attempt = Attempt(.none, patience: 2, status: .failed(code: "offline"))
    _ = attempt.blocked(afterSeconds: 20)
    attempt.watch.onOnline()

    #expect(!attempt.blocked(afterSeconds: 29))
    #expect(attempt.watch.patience == 2)
  }

  @Test("a tick of progress resets the window")
  func progressResets() {
    let attempt = Attempt(.none)
    _ = attempt.blocked(afterSeconds: 30)

    attempt.watch.onStatus(.bootstrapping(percent: 10))

    #expect(!attempt.blocked(afterSeconds: 30))
    #expect(attempt.blocked(afterSeconds: 10))
  }

  @Test("time while offline or asleep does not count")
  func stoppedClock() {
    let attempt = Attempt(.none)

    attempt.watch.tick(elapsedMs: 100_000, online: false, asleep: false)
    attempt.watch.tick(elapsedMs: 100_000, online: true, asleep: true)

    #expect(!attempt.watch.isBlocked)
  }

  @Test("a stall code held for 10 s is blocked once 15 s have passed, and one that clears is not")
  func stallCode() {
    let held = Attempt(.none, status: .failed(code: "cant_reach_tor"))
    #expect(!held.blocked(afterSeconds: 14))
    #expect(held.blocked(afterSeconds: 1))

    let cleared = Attempt(.none, status: .failed(code: "cant_reach_tor"))
    _ = cleared.blocked(afterSeconds: 9)
    cleared.watch.onStatus(.bootstrapping(percent: 5))
    #expect(!cleared.blocked(afterSeconds: 6))
  }

  @Test("a wrong clock never makes a verdict")
  func clockSkew() {
    let attempt = Attempt(.none, status: .failed(code: "clock_skewed"))

    #expect(!attempt.blocked(afterSeconds: 1000))
  }

  @Test("patience 2 doubles every window")
  func patience() {
    let attempt = Attempt(.none, patience: 2)

    #expect(!attempt.blocked(afterSeconds: 79))
    #expect(attempt.blocked(afterSeconds: 1))
  }

  @Test("leaving ready opens a new window")
  func leavingReady() {
    let attempt = Attempt(.none)
    _ = attempt.blocked(afterSeconds: 30)
    attempt.watch.onStatus(.ready)
    #expect(!attempt.blocked(afterSeconds: 500))

    attempt.watch.onStatus(.bootstrapping(percent: 0))

    #expect(!attempt.blocked(afterSeconds: 159))
    #expect(attempt.blocked(afterSeconds: 1))
  }

  @Test("after ready, offline for 20 s gives no verdict and for 60 s does")
  func offlineAfterReady() {
    let attempt = Attempt(.none)
    attempt.watch.onStatus(.ready)

    attempt.watch.onStatus(.failed(code: "offline"))

    #expect(!attempt.blocked(afterSeconds: 20))
    #expect(!attempt.blocked(afterSeconds: 39))
    #expect(attempt.blocked(afterSeconds: 1))
  }

  @Test("after ready, a named stall takes 40 s")
  func stallAfterReady() {
    let attempt = Attempt(.none)
    attempt.watch.onStatus(.ready)
    attempt.watch.onStatus(.bootstrapping(percent: 0))
    _ = attempt.blocked(afterSeconds: 100)

    attempt.watch.onStatus(.failed(code: "offline"))

    #expect(!attempt.blocked(afterSeconds: 39))
    #expect(attempt.blocked(afterSeconds: 1))
  }
}
