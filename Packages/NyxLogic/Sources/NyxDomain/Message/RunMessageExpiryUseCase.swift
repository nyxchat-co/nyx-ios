import NyxFoundation

/// Runs the lifetimes of messages while the app is unlocked: the disappearing-messages sweep and
/// the clean-up of view-once items (`docs/protocols/whistles.md`, "Messages, receipts and the
/// ratchet").
///
/// There is no background job and no alarm: without the PIN there is no database key, so nothing
/// can be deleted. The work starts when the signed-in shell opens (the session open is awaited),
/// and
/// - starts the clocks that are missing (`MessageLifetimeRepository.startMissingClocks()`),
/// - sweeps at once, which is what finishes a deadline that passed while the process was dead or
///   the app locked,
/// - then waits for the earliest `expires_at` and sweeps when it comes, again whenever that moves
///   (a send settles, a chat is read),
/// - sweeps each time the app comes to the foreground, since a suspended process runs no timer,
/// - consumes the view-once items with no use left, as the backlog shows up.
///
/// The wait is made of slices of at most 30 s against the wall clock, so a phone that
/// slept through a deadline sweeps within a slice of waking. A message held back by an item in
/// transfer is tried again every `heldBackRetryMs`. Each step checks that the session is still
/// usable and ends the work if not, since a locked app has no key: the next unlock builds the
/// shell, and this, again. Building the use case reaches no database: the repository is resolved
/// when the work starts.
public struct RunMessageExpiryUseCase: Sendable {
  /// How often a message held back by a transfer is tried again.
  static let heldBackRetryMs: Int64 = 30_000

  private let session: any SessionOpenWaiting
  private let usable: any SessionUsableCheck
  private let lifetimes: @Sendable () throws -> any MessageLifetimeRepository
  private let visibility: any AppVisibility
  private let clock: any NyxClock
  private let sleeper: any Clock<Duration>
  private let log: NyxLog

  public init(
    session: any SessionOpenWaiting, usable: any SessionUsableCheck,
    lifetimes: @escaping @Sendable () throws -> any MessageLifetimeRepository,
    visibility: any AppVisibility, clock: any NyxClock = SystemClock()
  ) {
    self.init(
      session: session, usable: usable, lifetimes: lifetimes, visibility: visibility, clock: clock,
      sleeper: ContinuousClock(), log: NyxLog(.persistence))
  }

  init(
    session: any SessionOpenWaiting, usable: any SessionUsableCheck,
    lifetimes: @escaping @Sendable () throws -> any MessageLifetimeRepository,
    visibility: any AppVisibility, clock: any NyxClock, sleeper: any Clock<Duration>,
    log: NyxLog
  ) {
    self.session = session
    self.usable = usable
    self.lifetimes = lifetimes
    self.visibility = visibility
    self.clock = clock
    self.sleeper = sleeper
    self.log = log
  }

  /// Runs until the caller is cancelled or the session stops being usable.
  ///
  /// - Throws: `CancellationError` only.
  public func callAsFunction() async throws {
    try await session.waitUntilSessionOpen()
    if !sessionUsable() { return }
    await withTaskGroup(of: Void.self) { work in
      work.addTask { await watchExpiry() }
      work.addTask { await watchViewOnce() }
      work.addTask { await watchForeground() }
    }
  }

  private func watchExpiry() async {
    do {
      let repository = try lifetimes()
      await startMissingClocks(repository)
      // The repository emits again on every message change: only a move of the deadline counts
      try await collectLatest(distinctUntilChanged(repository.observeNextExpiry())) { next in
        guard let next else { return }
        await sweep(repository, at: next)
      }
    } catch is CancellationError {
      return
    } catch {
      // The type only. The next unlock builds the shell, and this, again.
      log.error("Message expiry ended: \(errorTypeName(error))")
    }
  }

  /// A failure leaves the sweep of the clocks that do run.
  private func startMissingClocks(_ repository: any MessageLifetimeRepository) async {
    do {
      try await repository.startMissingClocks()
    } catch is CancellationError {
      return
    } catch {
      log.error("Starting missing clocks failed: \(errorTypeName(error))")
    }
  }

  /// Waits for `time`, then sweeps, and again while a transfer holds a message back.
  private func sweep(_ repository: any MessageLifetimeRepository, at time: Int64) async {
    do {
      while true {
        try await clock.wait(until: time, sleeper: sleeper)
        if !sessionUsable() { return }
        let result = try await repository.expireDue()
        if result.heldBack == 0 { return }
        try await sleeper.sleep(for: .milliseconds(Self.heldBackRetryMs))
      }
    } catch is CancellationError {
      return
    } catch {
      log.error("Message expiry pass failed: \(errorTypeName(error))")
    }
  }

  private func watchViewOnce() async {
    do {
      let repository = try lifetimes()
      try await collectLatest(repository.observeViewOnceBacklog()) { backlog in
        if backlog <= 0 || !sessionUsable() { return }
        do {
          _ = try await repository.consumeViewOnceBacklog()
        } catch is CancellationError {
          return
        } catch {
          log.error("View-once clean-up failed: \(errorTypeName(error))")
        }
      }
    } catch is CancellationError {
      return
    } catch {
      log.error("View-once clean-up ended: \(errorTypeName(error))")
    }
  }

  /// A sweep each time the app becomes visible: what ran out while the process was suspended goes
  /// at once, with the view-once items nobody is looking at.
  private func watchForeground() async {
    for await _ in visibility.starts {
      if Task.isCancelled { return }
      if !sessionUsable() { continue }
      do {
        let repository = try lifetimes()
        _ = try await repository.expireDue()
        _ = try await repository.consumeViewOnceBacklog()
      } catch is CancellationError {
        return
      } catch {
        log.error("Foreground sweep failed: \(errorTypeName(error))")
      }
    }
  }

  private func sessionUsable() -> Bool { usable.checkSessionUsable() }
}

/// Runs `action` for each value of `values`, cancelling the run for the value before it first:
/// Kotlin's `Flow.collectLatest`, over a stream that can fail. The cancelled run is awaited before
/// the next one starts, so two runs never overlap. Returns once `values` ends and the last run
/// has finished, or throws what ended `values`, with the run in flight cancelled and awaited. A
/// caller that is cancelled ends `values` too, and the run in flight is cancelled with it.
func collectLatest<Value: Sendable>(
  _ values: AsyncThrowingStream<Value, any Error>,
  _ action: @escaping @Sendable (Value) async -> Void
) async throws {
  var current: Task<Void, Never>?
  do {
    for try await value in values {
      current?.cancel()
      await current?.value
      current = Task {
        // A task cancelled before it starts still runs, unlike a Kotlin coroutine
        if Task.isCancelled { return }
        await action(value)
      }
    }
  } catch {
    current?.cancel()
    await current?.value
    throw error
  }
  // The stream ends when the caller is cancelled, and the run in flight is then cancelled with it
  if Task.isCancelled { current?.cancel() }
  await current?.value
}

/// `values` without a value that equals the one before it: Kotlin's `Flow.distinctUntilChanged`.
func distinctUntilChanged<Value: Sendable & Equatable>(
  _ values: AsyncThrowingStream<Value, any Error>
) -> AsyncThrowingStream<Value, any Error> {
  AsyncThrowingStream { continuation in
    let task = Task {
      var last: Value?
      do {
        for try await value in values {
          if let previous = last, previous == value { continue }
          last = value
          continuation.yield(value)
        }
        continuation.finish()
      } catch {
        continuation.finish(throwing: error)
      }
    }
    continuation.onTermination = { _ in task.cancel() }
  }
}
