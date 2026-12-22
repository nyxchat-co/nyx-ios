import Foundation
import NyxFoundation
import os

/// What the inbound pipeline holds, from the moment the socket reads a frame until the dispatch
/// stage, or the stage that drops it, is done with it: the number of frames and their characters
/// (UTF-16 code units, as `String.utf16.count`). Nyx-android's `inboundQueuedFrames` and
/// `inboundQueuedChars`.
///
/// Both are bounded (`AppConstants.WebSocket.maxInboundQueuedFrames`, `maxInboundQueuedChars`), so
/// a burst cannot grow the queues without limit. Where Android's OkHttp pushes frames at the app,
/// which can only drop one that does not fit and close the socket, a `URLSessionWebSocketTask` is
/// read one `receive()` at a time. So nothing is dropped here: while the budget is full the
/// transport does not read, `onFullChanged` tells it so, and the mediator's frames wait in the
/// connection until the stages have drained. A frame already read may take the budget past its
/// limit by itself, which is at most one frame of `maxInboundFrameBytes`.
final class InboundBudget: Sendable {
  private struct State {
    var frames = 0
    var chars = 0
    var isFull = false
  }

  private let maxFrames: Int
  private let maxChars: Int
  private let state = OSAllocatedUnfairLock(initialState: State())
  /// Told, with the lock released, each time the budget fills up or has room again.
  private let onFullChanged: @Sendable (Bool) -> Void

  init(
    maxFrames: Int = AppConstants.WebSocket.maxInboundQueuedFrames,
    maxChars: Int = AppConstants.WebSocket.maxInboundQueuedChars,
    onFullChanged: @escaping @Sendable (Bool) -> Void = { _ in }
  ) {
    self.maxFrames = maxFrames
    self.maxChars = maxChars
    self.onFullChanged = onFullChanged
  }

  /// Whether the pipeline holds as many frames or characters as it may.
  var isFull: Bool { state.withLock { $0.isFull } }

  /// The frames and characters held now.
  var held: (frames: Int, chars: Int) { state.withLock { ($0.frames, $0.chars) } }

  /// Takes a share for a frame of `chars` characters, which `InboundCharge.release()` gives back.
  func charge(chars: Int) -> InboundCharge {
    update { state in
      state.frames += 1
      state.chars += chars
    }
    return InboundCharge(budget: self, chars: chars)
  }

  fileprivate func release(chars: Int) {
    update { state in
      state.frames -= 1
      state.chars -= chars
    }
  }

  private func update(_ change: (inout State) -> Void) {
    let changed: Bool? = state.withLockUnchecked { state in
      change(&state)
      let full = state.frames >= maxFrames || state.chars >= maxChars
      guard full != state.isFull else { return nil }
      state.isFull = full
      return full
    }
    if let changed { onFullChanged(changed) }
  }
}

/// One frame's share of the `InboundBudget`. It moves with the frame, from the raw frame to the
/// message decoded from it (`transfer()`), and goes back once, at the stage that is done with it
/// (`release()`): releasing again, or after a transfer, does nothing.
final class InboundCharge: Sendable {
  private let budget: InboundBudget
  /// The characters held, or nil once released or transferred.
  private let held: OSAllocatedUnfairLock<Int?>

  fileprivate init(budget: InboundBudget, chars: Int?) {
    self.budget = budget
    held = OSAllocatedUnfairLock(initialState: chars)
  }

  /// Gives the share back, once.
  func release() {
    guard let chars = take() else { return }
    budget.release(chars: chars)
  }

  /// Hands the share to a new holder, which releases it in its turn; this one holds nothing after.
  func transfer() -> InboundCharge {
    InboundCharge(budget: budget, chars: take())
  }

  private func take() -> Int? {
    held.withLock { chars in
      defer { chars = nil }
      return chars
    }
  }
}

/// The gate of a transport's read loop: while paused, the loop waits before it reads the next
/// frame. Paused by the pipeline when its `InboundBudget` is full.
final class ReadGate: Sendable {
  private struct State {
    var paused = false
    var waiters: [UInt64: CheckedContinuation<Void, Never>] = [:]
    var nextID: UInt64 = 0
    /// Waiters whose task was cancelled before they parked.
    var cancelled: Set<UInt64> = []
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  /// Whether reads are held back.
  var isPaused: Bool { state.withLock { $0.paused } }

  /// Holds reads back, or lets them go on, releasing every waiter.
  func setPaused(_ paused: Bool) {
    let released: [CheckedContinuation<Void, Never>] = state.withLock { state in
      state.paused = paused
      guard !paused else { return [] }
      defer { state.waiters = [:] }
      return Array(state.waiters.values)
    }
    for waiter in released { waiter.resume() }
  }

  /// Returns at once while reads are allowed, and otherwise when they are, or when the task is
  /// cancelled.
  func waitUntilOpen() async {
    if !isPaused { return }
    let id = state.withLock { state in
      defer { state.nextID &+= 1 }
      return state.nextID
    }
    await withTaskCancellationHandler {
      await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        let resumeNow = state.withLock { state -> Bool in
          if state.cancelled.remove(id) != nil || !state.paused { return true }
          state.waiters[id] = continuation
          return false
        }
        if resumeNow { continuation.resume() }
      }
    } onCancel: {
      let waiter = state.withLock { state -> CheckedContinuation<Void, Never>? in
        if let waiter = state.waiters.removeValue(forKey: id) { return waiter }
        state.cancelled.insert(id)
        return nil
      }
      waiter?.resume()
    }
  }
}

/// Applies the `InboundBudget`'s fullness to the socket being read: a socket attached while the
/// budget is full starts paused, and the one attached last is paused and resumed with the budget.
/// Earlier sockets are closed or cancelled by then.
final class ReadPauser: Sendable {
  private let state = OSAllocatedUnfairLock(
    initialState: (socket: (any WebSocketTransport)?.none, paused: false))

  /// Pauses or resumes the reads of the attached socket, and of every socket attached later until
  /// this is called again. Under the lock, so an attach cannot overwrite a newer answer.
  func setPaused(_ paused: Bool) {
    state.withLock { state in
      state.paused = paused
      state.socket?.setReadPaused(paused)
    }
  }

  /// Makes `socket` the one this pauses and resumes.
  func attach(_ socket: any WebSocketTransport) {
    state.withLock { state in
      state.socket = socket
      if state.paused { socket.setReadPaused(true) }
    }
  }
}
