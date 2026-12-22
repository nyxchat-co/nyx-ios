/// The iterator of a stream that one `AsyncThrowingStream(unfolding:)` reads, made on the first
/// read. The unfolding stream calls its closure once per `next()`, so the iterator is used by one
/// task at a time as long as one task reads the mapped stream, as every caller here does (a
/// stream read by two tasks at once must not be built on this).
private final class UpstreamIterator<Base: AsyncSequence>: @unchecked Sendable {
  private let base: Base
  private var iterator: Base.AsyncIterator?

  init(_ base: Base) {
    self.base = base
  }

  func next() async throws -> Base.Element? {
    var current = iterator ?? base.makeAsyncIterator()
    defer { iterator = current }
    return try await current.next()
  }
}

/// Kotlin's `Flow.map`: `upstream` with each element transformed, read only as the result is read.
///
/// Like a cold flow, nothing is read from `upstream` until the result is iterated, an error of
/// `upstream` or of `transform` ends the result with that error, and cancelling the reader stops
/// the read of `upstream`. One task reads the result (see `UpstreamIterator`). Public for the data
/// layer, whose repositories map the stores' streams as Android's map the DAOs' flows.
public func mapStream<Element, Mapped>(
  _ upstream: AsyncThrowingStream<Element, any Error>,
  _ transform: @escaping @Sendable (Element) throws -> Mapped
) -> AsyncThrowingStream<Mapped, any Error> {
  let iterator = UpstreamIterator(upstream)
  return AsyncThrowingStream(unfolding: {
    guard let element = try await iterator.next() else { return nil }
    return try transform(element)
  })
}

/// `mapStream(_:_:)` for a `transform` that suspends, as the transform of Kotlin's `Flow.map` may:
/// the same cold stream, read by one task, ended by an error of `upstream` or of `transform`.
public func mapStreamAsync<Element, Mapped>(
  _ upstream: AsyncThrowingStream<Element, any Error>,
  _ transform: @escaping @Sendable (Element) async throws -> Mapped
) -> AsyncThrowingStream<Mapped, any Error> {
  let iterator = UpstreamIterator(upstream)
  return AsyncThrowingStream(unfolding: {
    guard let element = try await iterator.next() else { return nil }
    return try await transform(element)
  })
}

/// Kotlin's `combine(first, second) { a, b -> ... }.collect { ... }` on the main dispatcher, as a
/// view model collects two flows together: once both streams have a value, every value of either
/// goes to `receive` with the latest of the other, on the main actor, until both end. An error of
/// either stream ends the collection with it, and cancelling the caller stops reading both.
///
/// Public for the screens' view models, which combine a conversation with its messages as
/// Android's do.
@MainActor
public func collectCombined<First: Sendable, Second: Sendable>(
  _ first: AsyncThrowingStream<First, any Error>,
  _ second: AsyncThrowingStream<Second, any Error>,
  _ receive: @escaping @MainActor (First, Second) -> Void
) async throws {
  let latest = LatestPair(receive: receive)
  try await withThrowingTaskGroup(of: Void.self) { group in
    group.addTask {
      for try await value in first {
        try Task.checkCancellation()
        await latest.receive(first: value)
      }
    }
    group.addTask {
      for try await value in second {
        try Task.checkCancellation()
        await latest.receive(second: value)
      }
    }
    // `next()` rethrows the first error at once, where `waitForAll()` would wait for the other
    // stream to end first; leaving the group by the throw cancels the other reader.
    while try await group.next() != nil {}
  }
}

/// The latest value of each stream `collectCombined(_:_:_:)` reads, nil until it has one, which
/// hands both on once each has a value.
@MainActor
private final class LatestPair<First, Second> {
  private let receive: @MainActor (First, Second) -> Void
  private var first: First?
  private var second: Second?

  init(receive: @escaping @MainActor (First, Second) -> Void) {
    self.receive = receive
  }

  func receive(first value: First) {
    first = value
    if let second { receive(value, second) }
  }

  func receive(second value: Second) {
    second = value
    if let first { receive(first, value) }
  }
}
