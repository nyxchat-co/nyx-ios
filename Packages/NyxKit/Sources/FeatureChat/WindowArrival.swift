import NyxDomain

/// A jump waiting for the chat's window to hold one message: what Android's
/// `_uiState.first { state -> state.messages.any { it.id == messageId } }` inside
/// `withTimeoutOrNull` waits on.
///
/// `ChatViewModel` hands each window it shows to `windowChanged(to:)`; the wait ends with true when
/// one holds the message, and with false when `finish(found:)` is called for the timeout or the
/// jump's cancellation. It ends once: whichever comes first.
@MainActor
final class WindowArrival {
  private let target: String
  private var continuation: CheckedContinuation<Bool, Never>?
  private var outcome: Bool?

  init(target: String) {
    self.target = target
  }

  /// Whether the window the chat shows holds the target; ends the wait when it does.
  func windowChanged(to messages: [Message]) {
    guard outcome == nil, messages.contains(where: { $0.id == target }) else { return }
    finish(found: true)
  }

  /// Ends the wait with `found`, unless it has ended.
  func finish(found: Bool) {
    guard outcome == nil else { return }
    outcome = found
    continuation?.resume(returning: found)
    continuation = nil
  }

  /// Suspends until the wait ends, and answers whether the target arrived.
  func wait() async -> Bool {
    await withTaskCancellationHandler {
      await withCheckedContinuation { continuation in
        if let outcome {
          continuation.resume(returning: outcome)
        } else {
          self.continuation = continuation
        }
      }
    } onCancel: {
      Task { @MainActor in self.finish(found: false) }
    }
  }
}
