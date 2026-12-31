import Foundation
import NyxFoundation
import os

/// When the chat list shows the way back from Standard: at the first time it can in a process,
/// after the phone moved to another network, and a day after the list last drew it. It stays while
/// the app is in front, and goes with the background, a lock and a change of the level:
/// nyx-android's `ReturnRow`.
struct ReturnRow: Sendable, Equatable {
  var eligible = false
  /// The list has the row to draw.
  var shown = false
  /// The list has drawn it since it was last put there.
  var wasDrawn = false
  var shownAtMs: Int64?
  /// Another network, and the row not drawn since.
  var networkChanged = false

  private static let againMs =
    AppConstants.Mediator.standardReturnAgain.components.seconds * 1000

  /// `isEligible`: the app is in front and unlocked, and there is a level to go back to.
  func eligibility(_ isEligible: Bool, nowMs: Int64) -> ReturnRow {
    var next = self
    next.eligible = isEligible
    if !isEligible {
      next.shown = false
      next.wasDrawn = false
    } else if !shown && isDue(nowMs: nowMs) {
      next.shown = true
    }
    return next
  }

  /// The day is counted from here: a row no list drew is still due.
  func onDrawn(nowMs: Int64) -> ReturnRow {
    guard shown else { return self }
    var next = self
    next.wasDrawn = true
    next.shownAtMs = nowMs
    next.networkChanged = false
    return next
  }

  func onNetworkChanged(nowMs: Int64) -> ReturnRow {
    var next = self
    // A row that is up and drawn says it already
    if wasDrawn {
      next.shownAtMs = nowMs
    } else {
      next.shown = eligible
      next.networkChanged = true
    }
    return next
  }

  /// The person has just switched: it is not said back to them at once.
  func onSwitched(nowMs: Int64) -> ReturnRow {
    var next = self
    next.shown = false
    next.wasDrawn = false
    next.shownAtMs = nowMs
    next.networkChanged = false
    return next
  }

  private func isDue(nowMs: Int64) -> Bool {
    guard let last = shownAtMs else { return true }
    // A clock that was set back would otherwise hold it for as long as it was moved
    return networkChanged || nowMs < last || nowMs - last >= Self.againMs
  }
}

/// Whether the chat list offers the way back to the level the person left through the offer of
/// Standard (`ReturnRow`). The stored level is read only with the session open. It only offers;
/// `ReturnFromStandardUseCase` is what a tap runs.
public final class ObserveStandardReturnUseCase: Sendable {
  private struct Conditions: Sendable, Equatable {
    var sessionOpen = false
    var level: PrivacyLevel?
    var foreground = false
  }

  private struct State: Sendable {
    var started = false
    var conditions = Conditions()
    var row = ReturnRow()
  }

  private let routes: any MediatorRouteRepository
  private let tor: any TorRepository
  private let observeSessionOpen: @Sendable () -> AsyncStream<Bool>
  private let visibility: any AppVisibility
  private let nowMs: @Sendable () -> Int64
  private let state = OSAllocatedUnfairLock(initialState: State())
  private let shown = StateCell(false)

  /// `observeSessionOpen` yields whether a session is open and not locked. `nowMs` is wall time: a
  /// day counts the hours the phone slept too.
  public init(
    routes: any MediatorRouteRepository, tor: any TorRepository,
    observeSessionOpen: @escaping @Sendable () -> AsyncStream<Bool>,
    visibility: any AppVisibility,
    nowMs: @escaping @Sendable () -> Int64 = { Int64(Date().timeIntervalSince1970 * 1000) }
  ) {
    self.routes = routes
    self.tor = tor
    self.observeSessionOpen = observeSessionOpen
    self.visibility = visibility
    self.nowMs = nowMs
  }

  /// Whether the row shows, now and on every change.
  public func callAsFunction() -> AsyncStream<Bool> {
    start()
    return shown.observe()
  }

  /// The chat list drew the row. What shows stays as it is, so the Keychain is not read on the
  /// main actor, where the list draws.
  public func onDrawn() {
    let now = nowMs()
    state.withLock { $0.row = $0.row.onDrawn(nowMs: now) }
  }

  /// The level and the row, as last taken in.
  var seen: (level: PrivacyLevel?, row: ReturnRow) {
    state.withLock { ($0.conditions.level, $0.row) }
  }

  /// The person switches to Standard through the offer.
  public func switched() {
    start()
    step { $0.onSwitched(nowMs: $1) }
  }

  /// Follows from the first caller on, so that the background and a network change are seen while
  /// no chat list is read.
  public func start() {
    let first = state.withLock { state in
      defer { state.started = true }
      return !state.started
    }
    guard first else { return }
    let starts = visibility.starts
    let stops = visibility.stops
    change { [visibility] in $0.foreground = visibility.isVisible() }
    follow(starts) { [visibility] use, _ in
      use.change { $0.foreground = visibility.isVisible() }
    }
    follow(stops) { [visibility] use, _ in use.change { $0.foreground = visibility.isVisible() } }
    follow(observeSessionOpen()) { use, open in use.change { $0.sessionOpen = open } }
    follow(routes.observePrivacyLevel()) { use, level in use.change { $0.level = level } }
    follow(tor.networkChanges()) { use, _ in use.step { $0.onNetworkChanged(nowMs: $1) } }
  }

  private func follow<Value: Sendable>(
    _ values: AsyncStream<Value>,
    _ take: @escaping @Sendable (ObserveStandardReturnUseCase, Value) -> Void
  ) {
    Task { [weak self] in
      for await value in values {
        guard let self else { return }
        take(self, value)
      }
    }
  }

  private func change(_ update: @Sendable (inout Conditions) -> Void) {
    state.withLock { current in
      update(&current.conditions)
      settle(&current, current.row, nowMs: nowMs())
    }
  }

  private func step(_ move: @Sendable (ReturnRow, Int64) -> ReturnRow) {
    state.withLock { current in
      let now = nowMs()
      settle(&current, move(current.row, now), nowMs: now)
    }
  }

  private func settle(_ current: inout State, _ row: ReturnRow, nowMs: Int64) {
    let conditions = current.conditions
    // The stored level is asked for last: the Keychain is not read before the PIN
    let eligible =
      conditions.sessionOpen && conditions.foreground && conditions.level == .standard
      && routes.returnLevel() != nil
    current.row = row.eligibility(eligible, nowMs: nowMs)
    shown.value = current.row.shown
  }
}
