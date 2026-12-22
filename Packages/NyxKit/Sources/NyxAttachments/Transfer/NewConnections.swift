/// The values of `connections` after the first that are true: each new authenticated connection,
/// Kotlin's `drop(1).filter { it }` over a `StateFlow`. The first value is the state at the
/// moment of the call, which is no new connection. The stream ends when `connections` does, and
/// stops reading it when its consumer goes.
func newConnections(_ connections: AsyncStream<Bool>) -> AsyncStream<Void> {
  AsyncStream { continuation in
    let forwarding = Task {
      var first = true
      for await isConnected in connections {
        defer { first = false }
        if !first && isConnected { continuation.yield() }
      }
      continuation.finish()
    }
    continuation.onTermination = { _ in forwarding.cancel() }
  }
}
