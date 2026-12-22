import os

// The Kotlin `Flow` operators the attachment repositories apply to the stores' streams beside
// NyxDomain's `mapStream`: `distinctUntilChanged()` and `combine(flows)`. Like `mapStream`, each
// result is read by one task, and nothing of the upstream is read before the result is.

/// Kotlin's `Flow.distinctUntilChanged()`: `upstream` without an element equal to the one it
/// yielded before. The first element always goes; an error of `upstream` ends the result with it.
func distinctUntilChanged<Element: Equatable & Sendable>(
  _ upstream: AsyncThrowingStream<Element, any Error>
) -> AsyncThrowingStream<Element, any Error> {
  let reader = DistinctReader(upstream)
  return AsyncThrowingStream(unfolding: { try await reader.next() })
}

/// Kotlin's `combine(flows) { it.toList() }`: the latest element of each of `upstreams`, in their
/// order, once each has yielded one, and again whenever one yields. It ends when every upstream
/// has ended, and with the first error of any of them.
///
/// The upstreams are read in a task of their own from the first read of the result until the
/// result is released or ends; a reader that falls behind gets the latest combination only.
func combineLatest<Element: Sendable>(
  _ upstreams: [AsyncThrowingStream<Element, any Error>]
) -> AsyncThrowingStream<[Element], any Error> {
  let reader = CombiningReader(upstreams)
  return AsyncThrowingStream(unfolding: { try await reader.next() })
}

/// The upstream of `distinctUntilChanged(_:)` and the element it yielded last. Read by one task at
/// a time, as the unfolding stream calls it once per `next()`.
private final class DistinctReader<Element: Equatable & Sendable>: @unchecked Sendable {
  private var iterator: AsyncThrowingStream<Element, any Error>.AsyncIterator
  private var last: Element?

  init(_ upstream: AsyncThrowingStream<Element, any Error>) {
    iterator = upstream.makeAsyncIterator()
  }

  func next() async throws -> Element? {
    var current = iterator
    defer { iterator = current }
    while let element = try await current.next() {
      if let last, last == element { continue }
      last = element
      return element
    }
    return nil
  }
}

/// The combining of `combineLatest(_:)`: a task that reads every upstream and yields each new
/// combination to `output`, started on the first `next()` and cancelled when the result ends or
/// the reader goes. Read by one task at a time, as the unfolding stream calls it once per `next()`.
private final class CombiningReader<Element: Sendable>: @unchecked Sendable {
  private let upstreams: [AsyncThrowingStream<Element, any Error>]
  private var output: AsyncThrowingStream<[Element], any Error>.AsyncIterator?
  private var task: Task<Void, Never>?

  init(_ upstreams: [AsyncThrowingStream<Element, any Error>]) {
    self.upstreams = upstreams
  }

  deinit {
    task?.cancel()
  }

  func next() async throws -> [Element]? {
    var current = output ?? start()
    defer { output = current }
    return try await current.next()
  }

  private func start() -> AsyncThrowingStream<[Element], any Error>.AsyncIterator {
    let (combined, continuation) = AsyncThrowingStream.makeStream(
      of: [Element].self, throwing: (any Error).self, bufferingPolicy: .bufferingNewest(1))
    let upstreams = upstreams
    let combining = Task {
      let latest = OSAllocatedUnfairLock(
        initialState: [Element?](repeating: nil, count: upstreams.count))
      do {
        try await withThrowingTaskGroup(of: Void.self) { group in
          for (index, upstream) in upstreams.enumerated() {
            group.addTask {
              for try await element in upstream {
                // Yielded under the lock, so the combinations go out in the order they were made
                latest.withLock { latest in
                  latest[index] = element
                  let all = latest.compactMap { $0 }
                  if all.count == latest.count { continuation.yield(all) }
                }
              }
            }
          }
          try await group.waitForAll()
        }
        continuation.finish()
      } catch {
        continuation.finish(throwing: error)
      }
    }
    // A reader cancelled while it waits ends the result, and with it the reading
    continuation.onTermination = { _ in combining.cancel() }
    task = combining
    return combined.makeAsyncIterator()
  }
}
