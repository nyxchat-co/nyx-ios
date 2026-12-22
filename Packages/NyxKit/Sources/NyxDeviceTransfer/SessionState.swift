import NyxDomain
import NyxFoundation
import os

/// The state of one session and the rules both sides apply to it: Android's `advance`,
/// `advanceStreaming`, `setDone`, `fail` and `finish`, which `TransferServer` and `TransferClient`
/// each hold a copy of.
///
/// A terminal state is final. `finish()` runs the session's `onFinished` once.
final class SessionState: Sendable {
  private let cell = StateCell(DeviceTransferState.idle)
  private let lock = OSAllocatedUnfairLock()
  private let finished = OSAllocatedUnfairLock(initialState: false)
  private let onFinished: @Sendable () -> Void

  init(onFinished: @escaping @Sendable () -> Void) {
    self.onFinished = onFinished
  }

  var value: DeviceTransferState { cell.value }

  func observe() -> AsyncStream<DeviceTransferState> { cell.observe() }

  /// Moves to `next` unless the session ended.
  func advance(_ next: DeviceTransferState) {
    lock.withLock { if !cell.value.isTerminal { cell.value = next } }
  }

  /// Reports `bytes` while streaming.
  func advanceStreaming(_ bytes: Int64) {
    lock.withLock {
      if case .streaming = cell.value { cell.value = .streaming(bytes: bytes) }
    }
  }

  /// Moves from streaming to done.
  func setDone() {
    lock.withLock {
      if case .streaming = cell.value { cell.value = .done }
    }
  }

  /// Ends the session in `failed(reason)` unless it ended.
  ///
  /// - Returns: true when this call ended it.
  func fail(_ reason: DeviceTransferFailure) -> Bool {
    lock.withLock {
      guard !cell.value.isTerminal else { return false }
      cell.value = .failed(reason)
      return true
    }
  }

  /// Runs `onFinished`, the first time only.
  func finish() {
    let first = finished.withLock { finished in
      defer { finished = true }
      return !finished
    }
    if first { onFinished() }
  }
}

extension SecretBytes {
  /// A copy that the holder wipes on its own, for a key handed to a caller while the session keeps
  /// its own to wipe.
  func copy() -> SecretBytes {
    withUnsafeBytes { SecretBytes(copying: $0) }
  }
}
