/// Runs `action` for each value of `values`, cancelling the run for the value before it first:
/// Kotlin's `Flow.collectLatest`.
///
/// The cancelled run is awaited before the next one starts, so two runs never overlap, as
/// `collectLatest` joins the block it cancelled. Each run is a task of its own, which does nothing
/// when it is cancelled before it starts. Returns once `values` ends or the calling task is
/// cancelled, with the last run cancelled and awaited.
///
/// No repeat is dropped here: a `StateFlow` never hands a collector the value it handed it last,
/// and the streams this takes (`WebSocketRepository.observeIsConnected()`) yield only changes.
func collectLatest<Value: Sendable>(
  _ values: AsyncStream<Value>, _ action: @escaping @Sendable (Value) async -> Void
) async {
  var current: Task<Void, Never>?
  for await value in values {
    current?.cancel()
    await current?.value
    current = Task {
      // A task cancelled before it starts still runs, unlike a Kotlin coroutine.
      if Task.isCancelled { return }
      await action(value)
    }
  }
  current?.cancel()
  await current?.value
}
