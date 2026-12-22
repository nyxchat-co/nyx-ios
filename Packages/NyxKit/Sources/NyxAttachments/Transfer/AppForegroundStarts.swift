import NyxDomain
import NyxNetwork
import os

/// Each return of the app to the foreground, and whether it is in the foreground now, for the
/// transfers that wait for it (`docs/protocols/attachments.md`, "On the device"): a job the
/// platform refused to start in the background, an upload that a user-initiated job may only be
/// scheduled for while the app is visible, and an outbox replay that needs such a job. The port of
/// nyx-android's `data/attachments/transfer/AppForegroundStarts.kt`, over
/// `ApplicationProcessLifecycle`, the `ProcessLifecycleOwner` `ON_START` and `ON_STOP` of the
/// socket and the connectivity check.
///
/// The lifecycle is observed from construction, once, for the life of the object, where Android
/// reads `ProcessLifecycleOwner`'s current state; until its first report, which comes on the main
/// thread's next turn, the app reads as not visible.
///
/// A start or a stop is yielded under `yielding`, never under `state`: a cancel of a reader ends
/// its stream under the reader's task lock, which takes `state` to remove the observer, while a
/// yield to that reader takes the same task lock (as `StateCell` does).
public final class AppForegroundStarts: AppVisibility {
  private enum Edge {
    case start
    case stop
  }

  private struct State {
    var visible = false
    var nextObserver = 0
    var observers: [Int: (edge: Edge, continuation: AsyncStream<Void>.Continuation)] = [:]
  }

  private let state = OSAllocatedUnfairLock(initialState: State())
  private let yielding = OSAllocatedUnfairLock()

  /// The app's process lifecycle.
  public convenience init() {
    self.init(lifecycle: ApplicationProcessLifecycle())
  }

  /// The starts and stops `lifecycle` reports, which tests drive.
  init(lifecycle: any ProcessLifecycle) {
    lifecycle.observe { [weak self] inForeground in self?.changed(inForeground) }
  }

  deinit {
    for observer in state.withLock({ $0.observers.values }) { observer.continuation.finish() }
  }

  /// From a return to the foreground to the next time it leaves it, read from any thread, as the
  /// socket and the notifier read it.
  public func isVisible() -> Bool {
    state.withLock { $0.visible }
  }

  /// Yields on each return to the foreground while iterated, and once at the start when the app
  /// is in the foreground already, as a `DefaultLifecycleObserver` added to a started
  /// `ProcessLifecycleOwner` hears `ON_START` at once.
  public var starts: AsyncStream<Void> { observe(.start) }

  /// Yields each time the app leaves the foreground while iterated, as `ON_STOP` is heard.
  public var stops: AsyncStream<Void> { observe(.stop) }

  private func observe(_ edge: Edge) -> AsyncStream<Void> {
    let (stream, continuation) = AsyncStream.makeStream(
      of: Void.self, bufferingPolicy: .bufferingNewest(1))
    let id = yielding.withLock {
      let (id, visible) = state.withLock { state in
        let id = state.nextObserver
        state.nextObserver += 1
        state.observers[id] = (edge, continuation)
        return (id, state.visible)
      }
      // Under `yielding`, so a start that comes now is yielded once, not twice
      if edge == .start && visible { continuation.yield() }
      return id
    }
    continuation.onTermination = { [weak self] _ in
      _ = self?.state.withLock { $0.observers.removeValue(forKey: id) }
    }
    return stream
  }

  /// A report of the lifecycle: a return to the foreground is a start for every observer of
  /// starts, and leaving it a stop for every observer of stops.
  private func changed(_ inForeground: Bool) {
    yielding.withLock {
      let reached = state.withLock { state -> [AsyncStream<Void>.Continuation] in
        guard state.visible != inForeground else { return [] }
        state.visible = inForeground
        let edge: Edge = inForeground ? .start : .stop
        return state.observers.values.filter { $0.edge == edge }.map(\.continuation)
      }
      for observer in reached { observer.yield() }
    }
  }
}
