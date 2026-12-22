import NyxDomain
import os

@testable import FeatureOnboarding

/// An `ErasedNoticeStore` in memory, as Android's anonymous one.
final class MemoryNotice: ErasedNoticeStore {
  private let erased = OSAllocatedUnfairLock(initialState: false)

  func mark() { erased.withLock { $0 = true } }

  func consume() -> Bool {
    erased.withLock { erased in
      defer { erased = false }
      return erased
    }
  }
}

/// Records the call that starts the session: the stand-in for Android's mocked
/// `AuthenticationStateManager`.
@MainActor
final class RecordingSetupCompletion: SetupCompletionHandling {
  private(set) var callCount = 0
  /// Runs inside each call, to look at what the view model has published by then.
  var onCall: (@MainActor () -> Void)?

  /// What each call throws, after it ran `onCall`.
  var failure: (any Error)?

  func setSetupCompletedState(_ completed: Bool) {}

  func onSetupCompleted() async throws {
    callCount += 1
    onCall?()
    if let failure { throw failure }
  }
}

extension OperationState {
  var isIdle: Bool {
    if case .idle = self { true } else { false }
  }

  var isSuccess: Bool {
    if case .success = self { true } else { false }
  }

  /// The message of an error state, nil for any other.
  var errorMessage: String? {
    if case .error(let message) = self { message } else { nil }
  }
}
