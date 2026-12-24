import NyxFoundation
import NyxWake
import os

/// The one main connection a day that a phone at Maximum makes for what only waits on it
/// (`MainSocketWantedUseCase`). Its time is drawn at random and kept in the `WakeTagStore`, so a
/// restart neither forgets nor repeats it. One that came due while the app was not on screen is
/// made once it is, a random while later and so apart from the mailbox links. Below Maximum no time
/// is kept.
struct DailyMainDial: Sendable {
  /// The clock is read this often: a suspended app holds a longer sleep back.
  private static let check: Duration = .seconds(15 * 60)

  let store: WakeTagStore
  let isMaximum: @Sendable () -> Bool
  let isWanted: @Sendable () async -> Bool
  let settle: @Sendable () async -> Void
  let isUp: @Sendable (_ within: Duration) async -> Bool
  /// When each scan that still waits for its accept ends, epoch millis.
  let scansEndAt: @Sendable () async -> [Int64]
  var now: @Sendable () -> Int64 = { SystemClock().currentTimeMillis }
  var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
  var random: @Sendable (ClosedRange<Int64>) -> Int64 = { .random(in: $0) }
  private let draining = OSAllocatedUnfairLock(initialState: false)

  /// The daily connection is being made or is up, for the DIDs that only wait.
  var isDraining: Bool { draining.withLock { $0 } }

  /// Runs until cancelled, or until its time cannot be stored.
  func run() async {
    do {
      while true {
        guard isMaximum() else {
          try keep(nil)
          try await sleep(Self.check)
          continue
        }
        let wait = try await dueAt() - now()
        if wait > 0 {
          try await sleep(min(.milliseconds(wait), Self.check))
        } else {
          let late = now() + AppConstants.Mailbox.mainDialLate.wholeMilliseconds
          let most =
            await scansEndAt().contains { $0 < late }
            ? AppConstants.Mailbox.mainDialApartLate : AppConstants.Mailbox.mainDialApartMax
          try await sleep(drawn(AppConstants.Mailbox.mainDialApartMin, most))
          try await connectOnce()
        }
      }
    } catch {}
  }

  /// The stored time, or a new one when there is none or the clock was set back past it.
  private func dueAt() async throws -> Int64 {
    let latest = now() + AppConstants.Mailbox.mainDialGapMax.wholeMilliseconds
    if let stored = store.read().mainDialAt, stored <= latest { return stored }
    return try await due(in: gap())
  }

  private func connectOnce() async throws {
    // Before the dial, so an app that closes in the middle of it does not dial at every start
    try due(in: AppConstants.Mailbox.mainDialRetry)
    draining.withLock { $0 = true }
    defer {
      draining.withLock { $0 = false }
      // On a task of its own: this one is cancelled when the app leaves the screen
      Task { [settle] in await settle() }
    }
    guard await isWanted() else {
      try await due(in: gap())
      return
    }
    await settle()
    if await isUp(AppConstants.Mailbox.mainDialWait) {
      try await sleep(AppConstants.Mailbox.mainDialHold)
      try await due(in: gap())
    }
  }

  @discardableResult
  private func due(in wait: Duration) throws -> Int64 {
    let at = now() + wait.wholeMilliseconds
    try keep(at)
    return at
  }

  private func keep(_ at: Int64?) throws {
    try store.update {
      var next = $0
      next.mainDialAt = at
      return next
    }
  }

  /// Never past the end of a scan that is further off than the shortest gap, so each scan has a
  /// connection in the last hours of its life.
  private func gap() async -> Duration {
    let least = AppConstants.Mailbox.mainDialGapMin
    let latest = now() + AppConstants.Mailbox.mainDialWait.wholeMilliseconds
    let left = await scansEndAt().map { Duration.milliseconds($0 - latest) }.filter { $0 > least }
    let most = AppConstants.Mailbox.mainDialGapMax
    return drawn(least, min(left.min() ?? most, most))
  }

  private func drawn(_ least: Duration, _ most: Duration) -> Duration {
    .milliseconds(random(least.wholeMilliseconds...most.wholeMilliseconds))
  }
}
