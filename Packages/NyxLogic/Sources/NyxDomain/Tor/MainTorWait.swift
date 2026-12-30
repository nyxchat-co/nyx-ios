import NyxFoundation

/// The waiting for Tor a person has been through, and what the strip says of it. Pure: it takes
/// what changed, and how much time passed before it did.
///
/// The debt grows while a connection is waited for, is paid back second for second while connected,
/// and stands still in the background and with no network. So a short drop says nothing, drops that
/// follow each other closely add up, and only a long wait is said to be long. It never exceeds the
/// stall, so a long outage stops counting after that long connected. A lock or a turn to the
/// clearnet forgets it.
struct MainTorWait: Sendable {
  /// What changed.
  enum Input: Sendable {
    case session(open: Bool)
    case tor(Bool)
    case connected(Bool)
    case dialling(Bool)
    case foreground(Bool)
    case online(Bool)
    case bridging(Bool)
  }

  private var sessionOpen = false
  private var tor = false
  private var connected = false
  private var dialling = false
  private var foreground = true
  private var online = true
  private var bridging = false
  private(set) var debt: Duration = .zero
  /// Whether a wait of this session ended in a connection over Tor, so the start of Tor is behind
  /// it.
  private var connectedOnce = false
  private let stalledAfter: Duration

  init(stalledAfter: Duration) {
    self.stalledAfter = stalledAfter
  }

  private var waiting: Bool { sessionOpen && tor && dialling && !connected }
  private var paused: Bool { !foreground || !online }
  private var quiet: Duration {
    connectedOnce ? AppConstants.Mediator.onionQuiet : AppConstants.Mediator.onionFirstQuiet
  }

  /// Nil while nothing is waited for.
  var notice: MainTorNotice? {
    guard waiting else { return nil }
    if debt >= stalledAfter { return .stalled }
    if debt < quiet { return .quiet }
    return bridging ? .bridging : .connecting
  }

  /// How much more waiting changes the notice, or nil when waiting alone does not.
  var untilChange: Duration? {
    guard waiting, !paused else { return nil }
    if debt < quiet { return quiet - debt }
    return debt < stalledAfter ? stalledAfter - debt : nil
  }

  /// `time` passed with nothing changing.
  mutating func pass(_ time: Duration) {
    guard sessionOpen, tor, !paused else { return }
    if connected {
      debt = max(.zero, debt - time)
    } else if dialling {
      debt = min(stalledAfter, debt + time)
    }
  }

  mutating func take(_ input: Input) {
    switch input {
    case .session(let open):
      sessionOpen = open
      if !open { forget() }
    case .tor(let on):
      tor = on
      if !on { forget() }
    case .connected(let up):
      // Only a connection that was waited for: the clearnet socket can still be up for a moment
      // after the route moved to Tor
      if up && waiting { connectedOnce = true }
      connected = up
    case .dialling(let value): dialling = value
    case .foreground(let value): foreground = value
    case .online(let value): online = value
    case .bridging(let value): bridging = value
    }
  }

  private mutating func forget() {
    debt = .zero
    connectedOnce = false
  }
}
