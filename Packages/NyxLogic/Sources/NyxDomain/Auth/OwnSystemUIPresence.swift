import os

/// Whether a system prompt or sheet the app itself opened is up: Face ID, a permission question, the
/// App Store's sheets. The system takes the app out of the active state for it, which the privacy
/// cover would otherwise read as the person leaving.
public final class OwnSystemUIPresence: Sendable {
  public static let shared = OwnSystemUIPresence()

  /// How long after the last one answered the app may still be inactive: the system's closing
  /// animation, which ends well after the answer.
  static let closing = Duration.seconds(3)

  private struct State {
    var open = 0
    var isSceneActive = true
    var closedAt: ContinuousClock.Instant?
  }

  private let state = OSAllocatedUnfairLock(initialState: State())
  private let now: @Sendable () -> ContinuousClock.Instant

  public init(now: @escaping @Sendable () -> ContinuousClock.Instant = { .now }) {
    self.now = now
  }

  /// One is up, or closed so recently that the app may not be active again yet.
  public var excusesInactive: Bool {
    let moment = now()
    return state.withLock { state in
      state.open > 0 || state.closedAt.map { moment - $0 < Self.closing } ?? false
    }
  }

  /// The scene became active, after which nothing that has closed is excused any more, or is about
  /// to stop being active.
  public func sceneActive(_ isActive: Bool) {
    state.withLock {
      $0.isSceneActive = isActive
      if isActive { $0.closedAt = nil }
    }
  }

  public func begin() { state.withLock { $0.open += 1 } }

  /// `userLeft` says that the system took it down because the person left the app, after which
  /// nothing is excused.
  public func end(userLeft: Bool = false) {
    let moment = now()
    state.withLock {
      $0.open -= 1
      $0.closedAt = userLeft || $0.isSceneActive ? nil : moment
    }
  }

  /// Runs `show`, which puts up system UI and returns once it has answered.
  public func during<Answer>(
    isolation: isolated (any Actor)? = #isolation, _ show: () async throws -> Answer
  ) async rethrows -> Answer {
    begin()
    defer { end() }
    return try await show()
  }
}
