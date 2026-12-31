/// `work`, or nil once `limit` has passed on `sleeper`: the work is cancelled then, and waited
/// for.
func bounded<Value: Sendable>(
  _ limit: Duration, on sleeper: any Clock<Duration>, _ work: @escaping @Sendable () async -> Value
) async -> Value? {
  await withTaskGroup(of: Value?.self) { group in
    group.addTask { await work() }
    group.addTask {
      try? await sleeper.sleep(for: limit)
      return nil
    }
    var done: Value?
    for await value in group {
      if let value { done = value }
      group.cancelAll()
    }
    return done
  }
}
