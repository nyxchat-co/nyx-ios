import Foundation
import NyxDomain
import NyxTestSupport
import os

@testable import NyxAppCore

/// A `NavigationHandler` that records each call, as Android's tests verify a mocked one.
final class RecordingNavigationHandler: NavigationHandler {
  private let recorded = OSAllocatedUnfairLock<[NavigationEvent]>(initialState: [])

  var events: [NavigationEvent] { recorded.withLock { $0 } }

  /// The routes of the `navigate` calls, in order.
  var navigatedRoutes: [String] {
    events.compactMap {
      if case .navigate(let route, _) = $0 { route } else { nil }
    }
  }

  func navigate(_ route: String, options: NavOptions) {
    recorded.withLock { $0.append(.navigate(route: route, options: options)) }
  }

  func navigateUp() {
    recorded.withLock { $0.append(.navigateUp) }
  }

  func popUpTo(_ route: String, inclusive: Bool) {
    recorded.withLock { $0.append(.popUpTo(route: route, inclusive: inclusive)) }
  }

  func navigateAndClearStack(_ route: String) {
    recorded.withLock { $0.append(.navigateAndClearStack(route: route)) }
  }

  func parkToLogin() {
    recorded.withLock { $0.append(.parkToLogin) }
  }

  func restoreParked(fallback: String) {
    recorded.withLock { $0.append(.restoreParked(fallback: fallback)) }
  }
}

/// The two session flags a test sets: Android's tests' `MutableStateFlow`s behind a mocked
/// `AuthenticationStateManager`.
final class FakeSessionState: SessionStateSource {
  let authenticated: StateCell<Bool>
  let setupCompleted: StateCell<Bool>

  init(authenticated: Bool, setupCompleted: Bool = true) {
    self.authenticated = StateCell(authenticated)
    self.setupCompleted = StateCell(setupCompleted)
  }

  func observeIsAuthenticated() -> AsyncStream<Bool> { authenticated.observe() }

  func observeIsSetupCompleted() -> AsyncStream<Bool> { setupCompleted.observe() }
}

/// A value a test hands over later: Kotlin's `CompletableDeferred`.
final class Deferred<Value: Sendable>: Sendable {
  private let gate = TestGate()
  private let value = OSAllocatedUnfairLock<Value?>(initialState: nil)

  func complete(_ result: Value) {
    value.withLock { $0 = result }
    gate.open()
  }

  func await() async throws -> Value {
    try await gate.wait()
    guard let result = value.withLock({ $0 }) else { throw NotCompleted() }
    return result
  }

  /// The gate opened with no value, which `complete(_:)` never does.
  struct NotCompleted: Error {}
}

/// Names recorded from any thread.
final class NameLog: Sendable {
  private let names = OSAllocatedUnfairLock<[String]>(initialState: [])

  var all: [String] { names.withLock { $0 } }

  func record(_ name: String) {
    names.withLock { $0.append(name) }
  }
}

/// Lets the main actor run what is queued on it: the tasks a test cannot wait on by a condition,
/// because it checks that something did not happen.
@MainActor
func settle() async {
  for _ in 0..<200 { await Task.yield() }
}

/// The chat members the chat's slots hand back to, the camera's and the close confirmation's, each
/// call recorded, as Android's tests verify a mocked view model.
@MainActor
final class RecordingChat: ChatSlotHandling {
  enum Call: Equatable {
    case photoCaptured(jpeg: Data, rotationDegrees: Int)
    case cameraClosed
    case newCameraVideo
    case videoRecorded(sourceUri: String)
    case videoDiscarded(sourceUri: String)
    case closeWhistleConfirmed
    case closeWhistleDismissed
  }

  var offersVideo = false
  /// What `newCameraVideo()` answers.
  var newVideo: Result<CameraVideoTarget?, any Error> = .success(nil)
  private(set) var calls: [Call] = []

  func onPhotoCaptured(jpeg: Data, rotationDegrees: Int) {
    calls.append(.photoCaptured(jpeg: jpeg, rotationDegrees: rotationDegrees))
  }

  func onCameraClosed() {
    calls.append(.cameraClosed)
  }

  func newCameraVideo() async throws -> CameraVideoTarget? {
    calls.append(.newCameraVideo)
    return try newVideo.get()
  }

  func onCameraVideoRecorded(sourceUri: String) {
    calls.append(.videoRecorded(sourceUri: sourceUri))
  }

  func onCameraVideoDiscarded(sourceUri: String) {
    calls.append(.videoDiscarded(sourceUri: sourceUri))
  }

  func onCloseWhistleConfirmed() {
    calls.append(.closeWhistleConfirmed)
  }

  func onCloseWhistleDismissed() {
    calls.append(.closeWhistleDismissed)
  }
}
