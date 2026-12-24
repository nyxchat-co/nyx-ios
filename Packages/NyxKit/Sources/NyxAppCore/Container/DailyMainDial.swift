import NyxFoundation
import NyxWake
import os

/// The one main connection a day that a phone at Maximum makes for what only waits on it
/// (`MainSocketWantedUseCase`). Its time is drawn at random and kept in the `WakeTagStore`, so a
/// restart neither forgets nor repeats it. One that came due while the app was not on screen is
/// made once it is, a random while later and so apart from the mailbox links.
struct DailyMainDial: Sendable {
  /// The clock is read this often: a suspended app holds a longer sleep back.
  private static let check: Duration = .seconds(15 * 60)

  let store: WakeTagStore
  let isMaximum: @Sendable () -> Bool
  let isWanted: @Sendable () async -> Bool
  let settle: @Sendable () async -> Void
  let isUp: @Sendable (_ within: Duration) async -> Bool
  let isLate: @Sendable () async -> Bool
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
        let wait = isMaximum() ? try dueAt() - now() : Self.check.wholeMilliseconds
        if wait > 0 {
          try await sleep(min(.milliseconds(wait), Self.check))
        } else {
          let most =
            await isLate()
            ? AppConstants.Mailbox.mainDialApartLate : AppConstants.Mailbox.mainDialApartMax
          try await sleep(drawn(AppConstants.Mailbox.mainDialApartMin, most))
          try await connectOnce()
        }
      }
    } catch {}
  }

  /// The stored time, or a new one when there is none or the clock was set back past it.
  private func dueAt() throws -> Int64 {
    let latest = now() + AppConstants.Mailbox.mainDialGapMax.wholeMilliseconds
    if let stored = store.read().mainDialAt, stored <= latest { return stored }
    return try due(in: gap())
  }

  private func connectOnce() async throws {
    // Before the dial, so an app that dies in the middle of it does not dial at every start
    try due(in: AppConstants.Mailbox.mainDialRetry)
    draining.withLock { $0 = true }
    defer {
      draining.withLock { $0 = false }
      // On a task of its own: this one is cancelled when the app leaves the screen
      Task { [settle] in await settle() }
    }
    guard await isWanted() else {
      try due(in: gap())
      return
    }
    await settle()
    if await isUp(AppConstants.Mailbox.mainDialWait) {
      try due(in: gap())
      try await sleep(AppConstants.Mailbox.mainDialHold)
    }
  }

  @discardableResult
  private func due(in wait: Duration) throws -> Int64 {
    let at = now() + wait.wholeMilliseconds
    try store.update {
      var next = $0
      next.mainDialAt = at
      return next
    }
    return at
  }

  private func gap() -> Duration {
    drawn(AppConstants.Mailbox.mainDialGapMin, AppConstants.Mailbox.mainDialGapMax)
  }

  private func drawn(_ least: Duration, _ most: Duration) -> Duration {
    .milliseconds(random(least.wholeMilliseconds...most.wholeMilliseconds))
  }
}
