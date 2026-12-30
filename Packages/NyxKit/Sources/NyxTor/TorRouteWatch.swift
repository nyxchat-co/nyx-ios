import Foundation

/// One attempt: one client session on one route. It decides whether the route is blocked from the
/// engine's status and the time that counted. Pure: no clock, no tasks, no network.
///
/// The time counts only while the phone is online and the client awake. A stall code held long
/// enough, or no progress for the route's window, makes a verdict, never while the clock is wrong.
/// An attempt that has been `ready` showed that the route is not blocked here, so from then on each
/// window is `afterReadyPatience` times as long.
struct TorRouteWatch: Equatable {
  static let routeMinMs: Int64 = 15_000
  static let stallConfirmMs: Int64 = 10_000
  static let patienceMax = 8
  static let afterReadyPatience: Int64 = 4

  /// The codes that say Tor cannot be reached. `clock_skewed` is not one: no route works with a
  /// wrong clock.
  private static let stallCodes: Set<String> = [
    "offline", "filtered", "cant_reach_tor", "cant_bootstrap", "blocked", "bootstrap_failed",
  ]

  private let noProgressMs: Int64
  /// 1, doubled after every round in which every route failed, up to `patienceMax`.
  var patience: Int

  private var activeMs: Int64 = 0
  private var sinceProgressMs: Int64 = 0
  private var stalledMs: Int64 = 0
  private var best = -1
  private var status: TorStatus = .off
  /// Whether this attempt has been `ready`: its verdicts say nothing of a blocked network.
  private(set) var hasBeenReady = false

  init(route: TorBridgeSetting, patience: Int = 1) {
    switch route {
    case .none: noProgressMs = 40_000
    case .webtunnel: noProgressMs = 75_000
    case .snowflake: noProgressMs = 120_000
    }
    self.patience = patience
  }

  var activeSeconds: Int64 { activeMs / 1000 }

  /// Takes the status the engine reports. Progress is a percentage above any seen in this attempt;
  /// leaving `ready` opens a new window.
  mutating func onStatus(_ next: TorStatus) {
    guard next != status else { return }
    let wasReady = status == .ready
    status = next
    switch next {
    case .bootstrapping(let percent):
      if wasReady { resetWindow() }
      if percent > best {
        best = percent
        sinceProgressMs = 0
      }
      stalledMs = 0
    case .failed(let code):
      if wasReady { resetWindow() }
      if !Self.stallCodes.contains(code) { stalledMs = 0 }
    case .ready:
      hasBeenReady = true
      resetWindow()
      best = -1
    case .off:
      break
    }
  }

  /// Counts `elapsedMs` when the phone is online and the client awake.
  mutating func tick(elapsedMs: Int64, online: Bool, asleep: Bool) {
    guard online, !asleep, status != .ready else { return }
    activeMs += elapsedMs
    sinceProgressMs += elapsedMs
    if case .failed(let code) = status, Self.stallCodes.contains(code) { stalledMs += elapsedMs }
  }

  /// The phone came back online on the same network: the stall Arti kept from the offline time is
  /// not evidence, so a new window opens. Patience stays.
  mutating func onOnline() {
    resetWindow()
  }

  /// Whether the route is judged blocked.
  var isBlocked: Bool { trigger != nil }

  /// What makes the verdict, for the log: `code` or `no_progress`; nil while the route is not
  /// judged blocked.
  var trigger: String? {
    if status == .ready || status == .failed(code: "clock_skewed") { return nil }
    let scale = Int64(patience) * (hasBeenReady ? Self.afterReadyPatience : 1)
    guard activeMs >= Self.routeMinMs * scale else { return nil }
    if stalledMs >= Self.stallConfirmMs * scale { return "code" }
    if sinceProgressMs >= noProgressMs * scale { return "no_progress" }
    return nil
  }

  private mutating func resetWindow() {
    activeMs = 0
    sinceProgressMs = 0
    stalledMs = 0
    best = -1
  }
}
