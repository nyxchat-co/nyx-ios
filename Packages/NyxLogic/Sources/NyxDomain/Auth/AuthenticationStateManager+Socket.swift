import NyxFoundation
import os

/// The mediator socket's part of closing a session: it goes down first, and the inbound
/// handlers get a bounded time to finish.
extension AuthenticationStateManager {
  /// Takes the mediator socket down before Navia is closed.
  ///
  /// The socket's starter also disconnects once it sees `isAuthenticated` turn false, but it does
  /// so from its own observer, which can run before or after Navia is closed. A dial or an ACK pack
  /// in that window would open Navia again behind the login screen.
  ///
  /// A failed disconnect does not stop the Navia cleanup: a lock must close Navia either way.
  ///
  /// - Throws: `CancellationError` only, which the use case lets through.
  func endSocketSession(_ disconnectWebSocket: DisconnectWebSocketUseCase) async throws {
    if case .error = try await disconnectWebSocket() {
      log.warning("Socket disconnect failed before Navia cleanup")
    }
  }

  /// What the wait for the inbound handlers came to.
  enum InboundWait: Sendable {
    case idle
    case timedOut
    case failed(any Error)
  }

  /// Waits, for at most `AppConstants.WebSocket.sessionCloseInboundWait`, until the inbound
  /// message whose handlers were running when `endSocketSession(_:)` took the socket down has been
  /// through them (`DisconnectWebSocketUseCase.awaitInboundIdle()`). Called between the socket and
  /// Navia.
  ///
  /// That message's journal row is PENDING and its ACK is held back until the handlers are done,
  /// so a handler that the Navia close cut off is run again by the replay after the next PIN, and
  /// the attempt it was cut off in is not counted against it. With the `KeyGate` already closed, the handler finishes on the
  /// Navia that is still open and cannot open it again once it is shut. Messages queued behind it
  /// reach no handler: the disconnect retired their connection.
  ///
  /// The wait never stands in the way of the Navia close: it ends at the bound, logged with a fixed
  /// line, a failed wait is logged by its type, and the close follows either way. The wait and its
  /// bound run on tasks of their own, so a cancelled caller does not cut it short, and the close
  /// does not come early and cut the handler off; at the bound, the wait is cancelled and the close
  /// does not wait for it to end. It runs under the session lock, so a PIN or a logout that comes
  /// meanwhile waits for it too, which happens only while a message is in its handlers.
  func awaitInboundHandlers(_ disconnectWebSocket: DisconnectWebSocketUseCase) async {
    switch await waitForInboundIdle(disconnectWebSocket) {
    case .idle:
      break
    case .timedOut:
      log.warning("Inbound message handlers still running - Navia closes without them")
    case .failed(let error):
      // The type only: the message of a failure can carry identifiers.
      log.warning("Wait for the inbound message handlers failed: \(errorTypeName(error))")
    }
  }

  /// Races `awaitInboundIdle()` against the bound, each on a task of its own, and answers with
  /// whichever ends first; both are cancelled then, and neither is waited for.
  func waitForInboundIdle(_ disconnectWebSocket: DisconnectWebSocketUseCase) async
    -> InboundWait
  {
    struct Race: Sendable {
      var outcome: InboundWait?
      var waiter: CheckedContinuation<InboundWait, Never>?
    }
    let race = OSAllocatedUnfairLock(initialState: Race())
    let finish: @Sendable (InboundWait) -> Void = { outcome in
      race.withLock { race -> CheckedContinuation<InboundWait, Never>? in
        guard race.outcome == nil else { return nil }
        race.outcome = outcome
        defer { race.waiter = nil }
        return race.waiter
      }?.resume(returning: outcome)
    }

    let idle = Task {
      do {
        try await disconnectWebSocket.awaitInboundIdle()
        finish(.idle)
      } catch {
        finish(.failed(error))
      }
    }
    let clock = clock
    let bound = Task {
      do {
        try await clock.sleep(for: AppConstants.WebSocket.sessionCloseInboundWait)
        finish(.timedOut)
      } catch {
        // Cancelled once the wait ended first.
      }
    }

    let outcome = await withCheckedContinuation {
      (continuation: CheckedContinuation<InboundWait, Never>) in
      let ended = race.withLock { race -> InboundWait? in
        if let outcome = race.outcome { return outcome }
        race.waiter = continuation
        return nil
      }
      if let ended { continuation.resume(returning: ended) }
    }
    idle.cancel()
    bound.cancel()
    return outcome
  }
}
