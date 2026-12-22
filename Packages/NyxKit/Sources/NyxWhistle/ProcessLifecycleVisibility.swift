import Foundation
import NyxNetwork
import os

/// `WhistleVisibility` over the app's `ProcessLifecycle`: whether the app is in the foreground, and
/// a stream of each return to it and each departure from it.
///
/// The lifecycle is observed once, here, so the links share one observer. A stream yields from the
/// moment it is made; the state the app is in when a stream is made is read with `isVisible()`.
public final class ProcessLifecycleVisibility: WhistleVisibility {
  private struct State {
    var visible = false
    var starts: [UUID: AsyncStream<Void>.Continuation] = [:]
    var stops: [UUID: AsyncStream<Void>.Continuation] = [:]
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  public init(lifecycle: any ProcessLifecycle) {
    lifecycle.observe { [weak self] inForeground in self?.changed(inForeground) }
  }

  public func isVisible() -> Bool { state.withLock { $0.visible } }

  public var starts: AsyncStream<Void> { stream(starts: true) }

  public var stops: AsyncStream<Void> { stream(starts: false) }

  private func changed(_ inForeground: Bool) {
    let waiting = state.withLock { state -> [AsyncStream<Void>.Continuation] in
      // The lifecycle reports the foreground at its start, and again on each return: only a
      // change is an event
      if state.visible == inForeground { return [] }
      state.visible = inForeground
      return Array((inForeground ? state.starts : state.stops).values)
    }
    for continuation in waiting { continuation.yield() }
  }

  private func stream(starts: Bool) -> AsyncStream<Void> {
    let (stream, continuation) = AsyncStream.makeStream(of: Void.self)
    let id = UUID()
    state.withLock { state in
      if starts { state.starts[id] = continuation } else { state.stops[id] = continuation }
    }
    continuation.onTermination = { [weak self] _ in
      self?.state.withLock { state in
        if starts {
          state.starts.removeValue(forKey: id)
        } else {
          state.stops.removeValue(forKey: id)
        }
      }
    }
    return stream
  }
}
