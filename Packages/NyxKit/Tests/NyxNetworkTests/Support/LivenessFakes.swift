import Foundation
import os

@testable import NyxNetwork

/// A `WebSocketLivenessTarget` that records every call, in order, as Android's tests verify a mock
/// `WebSocketManager`.
final class FakeLivenessTarget: WebSocketLivenessTarget {
  enum Call: Sendable, Equatable {
    case checkLiveness(backgroundFor: Duration?)
    case defaultNetworkChanged(Int64?)
    case defaultNetworkBlockedChanged(Bool)
    case connect
    case disconnect
  }

  private let recorded = OSAllocatedUnfairLock(initialState: [Call]())

  /// The calls since the last `clear()`, oldest first.
  var calls: [Call] { recorded.withLock { $0 } }

  /// Forgets the calls so far: Mockito's `clearInvocations`.
  func clear() {
    recorded.withLock { $0 = [] }
  }

  func checkLiveness(backgroundFor: Duration?) {
    record(.checkLiveness(backgroundFor: backgroundFor))
  }

  func onDefaultNetworkChanged(_ handle: Int64?) { record(.defaultNetworkChanged(handle)) }

  func onDefaultNetworkBlockedChanged(_ blocked: Bool) {
    record(.defaultNetworkBlockedChanged(blocked))
  }

  func connect() { record(.connect) }

  func disconnect() { record(.disconnect) }

  private func record(_ call: Call) {
    recorded.withLock { $0.append(call) }
  }
}

/// An `AppLifecycleSource` the test drives: it keeps the observers and reports to them.
final class FakeAppLifecycle: AppLifecycleSource {
  private let observers = OSAllocatedUnfairLock(
    initialState: [@Sendable (AppLifecycleEvent) -> Void]())

  var observerCount: Int { observers.withLock { $0.count } }

  func observe(_ onEvent: @escaping @Sendable (AppLifecycleEvent) -> Void) {
    observers.withLock { $0.append(onEvent) }
  }

  /// Reports `event` to every observer.
  func report(_ event: AppLifecycleEvent) {
    for observer in observers.withLock({ $0 }) { observer(event) }
  }
}

/// A `DefaultNetworkSource` that keeps the registered callbacks and counts every registration, as
/// Robolectric's `ConnectivityManager` and a Mockito one do.
final class FakeDefaultNetworkSource: DefaultNetworkSource {
  private let state = OSAllocatedUnfairLock(
    initialState: (
      callbacks: [ObjectIdentifier](), registrations: [ObjectIdentifier](),
      unregistrations: [ObjectIdentifier]()
    ))

  /// The callbacks registered now.
  var callbacks: [ObjectIdentifier] { state.withLock { $0.callbacks } }

  /// Every registration so far, by callback.
  var registrations: [ObjectIdentifier] { state.withLock { $0.registrations } }

  /// Every unregistration so far, by callback.
  var unregistrations: [ObjectIdentifier] { state.withLock { $0.unregistrations } }

  func register(_ callback: any DefaultNetworkCallback) {
    let id = ObjectIdentifier(callback)
    state.withLock { state in
      state.registrations.append(id)
      if !state.callbacks.contains(id) { state.callbacks.append(id) }
    }
  }

  func unregister(_ callback: any DefaultNetworkCallback) {
    let id = ObjectIdentifier(callback)
    state.withLock { state in
      state.unregistrations.append(id)
      state.callbacks.removeAll { $0 == id }
    }
  }
}
