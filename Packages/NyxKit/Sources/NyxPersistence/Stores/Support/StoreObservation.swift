import GRDB

/// Room's `Flow` of a DAO query, on GRDB's `ValueObservation`: what a store's observing method
/// returns, through `NyxDatabase.observe(_:)`. This is the one file that uses `ValueObservation`
/// (`DaoFlowEndOnLockTests`), so the lock ends every stream through the one registry.
///
/// The stream gives what `fetch` reads, once at the start and again after each write transaction
/// that commits a change to what it read, until the reader stops reading:
///
/// - **One stream per call**, as each `collect` of a Room flow runs its own query. A stream has one
///   reader; a second reader needs a second call.
/// - **Started when made.** The first read runs as soon as the stream is made, where a Room flow
///   reads when it is collected. Both give the reader the database as it is when it reads.
/// - **Newest value only** (`bufferingNewest(1)`): a reader that falls behind gets the latest value
///   and skips the ones in between, as Room's invalidation, which is conflated, re-runs the query
///   once for any number of changes.
/// - **Tracks what it read.** GRDB re-reads after a change to the columns `fetch` read; Room
///   re-runs the query after any change to the tables it names. A write to a column the query
///   does not read emits again on Android, with the same value, and not here. Neither compares
///   values: a write that leaves what `fetch` reads as it was still emits it again.
/// - **Ends with the error** a read throws, as a Room flow does, except while the database is
///   locked: the lock ends every stream without an error (`ObservationRegistry`), and a read that
///   fails because the lock closed the pool ends the same way. A collector that outlives the lock
///   sees a finished stream, not a failed one, and resubscribes after the next unlock.
/// - **Stops** when the reader's task is cancelled, when it stops iterating, or when the stream is
///   released unread: the observation is cancelled with it.
enum StoreObservation {
  /// The values `fetch` reads in `pool`, as described above, registered in `registry`. A stream
  /// made while `registry` is locked is finished at once, empty.
  static func stream<Value: Sendable>(
    in pool: DatabasePool,
    registry: ObservationRegistry,
    failure: @escaping @Sendable (any Error) -> any Error = { $0 },
    _ fetch: @escaping @Sendable (Database) throws -> Value
  ) -> AsyncThrowingStream<Value, any Error> {
    AsyncThrowingStream(bufferingPolicy: .bufferingNewest(1)) { continuation in
      guard !registry.isLocked else {
        continuation.finish()
        return
      }
      let cancellable = ValueObservation.tracking(fetch).start(
        in: pool, scheduling: .task,
        onError: { error in
          if registry.isLocked {
            continuation.finish()
          } else {
            continuation.finish(throwing: failure(error))
          }
        },
        onChange: { value in continuation.yield(value) })
      let id = registry.register {
        cancellable.cancel()
        continuation.finish()
      }
      guard let id else {
        // The lock came between the check and the registration
        cancellable.cancel()
        continuation.finish()
        return
      }
      continuation.onTermination = { _ in
        cancellable.cancel()
        registry.unregister(id)
      }
    }
  }
}
