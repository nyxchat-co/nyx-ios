import NyxDomain
import os

/// A `SessionUsableCheck` whose answer the test sets: Android's `session = { usable }`.
public final class FakeSessionUsable: SessionUsableCheck {
  private struct State {
    var usable = true
    /// How many more checks answer `usable`, or nil for no limit.
    var checksLeft: Int?
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  public init() {}

  public var usable: Bool {
    get { state.withLock { $0.usable } }
    set { state.withLock { $0.usable = newValue } }
  }

  /// The session ends after `count` checks: the next one finds it unusable.
  public func usableAfter(checks count: Int) {
    state.withLock { $0.checksLeft = count }
  }

  public func checkSessionUsable() -> Bool {
    state.withLock { state in
      guard let left = state.checksLeft else { return state.usable }
      state.checksLeft = max(left - 1, 0)
      return state.usable && left > 0
    }
  }
}
