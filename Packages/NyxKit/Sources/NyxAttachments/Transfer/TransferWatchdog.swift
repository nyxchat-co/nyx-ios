import NyxDomain
import NyxNetwork

/// The delays of `TransferManager`'s watchdog on its waiting flag, and the loop that keeps them
/// (`docs/protocols/attachments.md`, "On the device"). The port of the watchdog in nyx-android's
/// `TransferManager.kt`.
///
/// Idle until `wake()`, which the manager calls each time the flag is armed. Each look sleeps the
/// delay first, 5 s, then twice the last, up to 60 s, and ends the parking when the manager says
/// it may (`claim`): the flag is clearer than any event that is not coming (a connection that
/// authenticated before the job armed the flag, a job the platform refused with the app and the
/// socket both up). A look that finds a condition missing goes idle again: the event that makes it
/// true reschedules by itself. It runs again only for a pass that ends waiting again, never to look
/// at the queue on its own. `restart()` starts the delay again at 5 s, also for a sleep in
/// progress; `wake()` does not, so a pass that keeps ending waiting is retried ever more slowly.
final class TransferWatchdog: Sendable {
  static let initialDelay: Duration = .seconds(5)
  static let maxDelay: Duration = .seconds(60)

  private let clock: any Clock<Duration>
  private let signals: AsyncStream<Void>
  private let armed: AsyncStream<Void>.Continuation

  /// Counts the restarts, so a sleeping watchdog sees one.
  private let restarts = StateCell(0)

  init(clock: any Clock<Duration>) {
    self.clock = clock
    (signals, armed) = AsyncStream.makeStream(of: Void.self, bufferingPolicy: .bufferingNewest(1))
  }

  /// The flag was armed: one look at it is enough, however often it was armed since the last.
  func wake() {
    armed.yield()
  }

  func restart() {
    restarts.value += 1
  }

  /// Looks at the flag until the task is cancelled. `isParked` reads it; `claim` clears it when
  /// the manager may hand the queue over now, and says whether it did; `reschedule` hands the queue
  /// over.
  func run(
    isParked: () -> Bool, claim: () -> Bool, reschedule: () async -> Void
  ) async {
    var delay = Self.initialDelay
    var seen = restarts.value
    for await _ in signals {
      while isParked() {
        if restarts.value != seen {
          seen = restarts.value
          delay = Self.initialDelay
        }
        do {
          if try await restarted(since: seen, within: delay) { continue }
        } catch {
          return
        }
        guard claim() else { break }
        delay = min(delay * 2, Self.maxDelay)
        await reschedule()
      }
    }
  }

  /// Whether a restart came within `delay`.
  private func restarted(since seen: Int, within delay: Duration) async throws -> Bool {
    let restarts = restarts
    let came: Void? = try await withTimeoutOrNil(delay, clock: clock) {
      for await count in restarts.observe() where count != seen { return }
      try Task.checkCancellation()
    }
    return came != nil
  }
}
