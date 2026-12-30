import Foundation
import NyxDomain
import NyxGroupCall

/// When a ringing call asks the room whether anybody is still in it
/// (`docs/protocols/group-calls.md`, "Who is notified"). The first peek comes 4 to 6 s after the
/// ring starts and then one every 4 to 6 s; an empty room takes the ring down, and so does one the
/// mediator does not know when asked twice in a row. Any other answer that is not a count keeps it,
/// waiting at least as long as the server asked. The 45 s the ring lasts anyway is not the watch's.
struct GroupCallRingWatch {
  enum Step: Equatable {
    case stop
    case peekAgain(afterMs: Int64)
  }

  static let peekMinMs: Int64 = 4_000
  static let peekMaxMs: Int64 = 6_000
  static let notFoundAgainMs: Int64 = 2_000

  private var wasNotFound = false

  static func period() -> Int64 { Int64.random(in: peekMinMs...peekMaxMs) }

  /// Whether a start waited in the queue, so its room is peeked once before it rings.
  static func isLate(receivedAt: Int64, now: Int64) -> Bool {
    now - receivedAt >= GroupCallLimits.ringPeekAfterMs
  }

  mutating func next(after answer: GroupCallPeek, periodMs: Int64) -> Step {
    if answer.count == 0 || (answer.notFound && wasNotFound) { return .stop }
    wasNotFound = answer.notFound
    if answer.notFound { return .peekAgain(afterMs: Self.notFoundAgainMs) }
    return .peekAgain(afterMs: max(periodMs, answer.retryAfterMs ?? 0))
  }

  /// Peeks `call` until its room is found empty, which returns true, or the task is cancelled.
  static func run(
    _ call: GroupCall, peek: @Sendable (GroupCall) async -> GroupCallPeek,
    periodMs: @Sendable () -> Int64
  ) async -> Bool {
    var watch = GroupCallRingWatch()
    var wait = periodMs()
    while !Task.isCancelled {
      try? await Task.sleep(for: .milliseconds(wait))
      guard !Task.isCancelled else { return false }
      let step = watch.next(after: await peek(call), periodMs: periodMs())
      guard !Task.isCancelled else { return false }
      switch step {
      case .stop: return true
      case .peekAgain(let afterMs): wait = afterMs
      }
    }
    return false
  }
}
