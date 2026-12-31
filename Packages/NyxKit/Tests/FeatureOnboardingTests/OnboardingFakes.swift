import NyxDomain
import os

@testable import FeatureOnboarding

/// An `ErasedNoticeStore` in memory, as Android's anonymous one.
final class MemoryNotice: ErasedNoticeStore {
  private let erased = OSAllocatedUnfairLock<ErasedNotice?>(initialState: nil)

  func mark(_ notice: ErasedNotice) { erased.withLock { $0 = notice } }

  func consume() -> ErasedNotice? {
    erased.withLock { erased in
      defer { erased = nil }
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

  func onSetupAbandoned() async {}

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
