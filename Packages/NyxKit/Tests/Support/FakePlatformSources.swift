import NyxNetwork
import os

// The platform sources NyxNetwork reads, the network path and the process lifecycle, driven by the
// test: what the connectivity repository's and the attachment transfers' tests share.

/// A `NetworkPathSource` whose path the test sets, and whose changes the test reports.
public final class FakePathSource: NetworkPathSource {
  private let state = OSAllocatedUnfairLock(
    initialState: (
      path: NetworkPathReading?.none, onUpdate: (@Sendable () -> Void)?.none, starts: 0, stops: 0
    ))

  public init(_ path: NetworkPathReading? = nil) {
    state.withLock { $0.path = path }
  }

  public var starts: Int { state.withLock { $0.starts } }

  public var stops: Int { state.withLock { $0.stops } }

  /// Sets the path from now on, without reporting a change.
  public func set(_ path: NetworkPathReading?) {
    state.withLock { $0.path = path }
  }

  /// Reports a change of the path, as `NWPathMonitor`'s handler does.
  public func reportChange() {
    let onUpdate = state.withLock { $0.onUpdate }
    onUpdate?()
  }

  /// Sets the path and reports the change.
  public func change(to path: NetworkPathReading) {
    set(path)
    reportChange()
  }

  public func start(onUpdate: @escaping @Sendable () -> Void) {
    state.withLock { state in
      state.onUpdate = onUpdate
      state.starts += 1
    }
  }

  public func stop() {
    state.withLock { state in
      state.onUpdate = nil
      state.stops += 1
    }
  }

  public var currentPath: NetworkPathReading? { state.withLock { $0.path } }
}

/// A `ProcessLifecycle` the test drives: it keeps the observers and reports to them.
public final class FakeProcessLifecycle: ProcessLifecycle {
  private let observers = OSAllocatedUnfairLock(initialState: [@Sendable (Bool) -> Void]())

  public var observerCount: Int { observers.withLock { $0.count } }

  public init() {}

  public func observe(_ onChange: @escaping @Sendable (Bool) -> Void) {
    observers.withLock { $0.append(onChange) }
  }

  /// The process returns to the foreground.
  public func foreground() { report(true) }

  /// The process leaves the foreground.
  public func background() { report(false) }

  private func report(_ foreground: Bool) {
    for observer in observers.withLock({ $0 }) { observer(foreground) }
  }
}
