import NyxDomain
import NyxProtocol
import NyxTestSupport
import Testing
import os

/// The repository's directory as Android's tests hold it, a `MutableStateFlow<OrgDirectory?>`:
/// each subscriber gets the current value first, then each new one, conflated to the latest, and
/// a value equal to the current one emits nothing.
///
/// A subscriber waiting for the next value is parked; `parkedCount` says how many are, so
/// `settle(_:feed:clock:)` can tell a view model whose only job left is the observation from one
/// that is still busy. A cancelled subscriber stops waiting and ends its stream.
final class DirectoryFeed: Sendable {
  private struct State: Sendable {
    var value: OrgDirectory?
    var version = 0
    var waiters: [Int: CheckedContinuation<Void, Never>] = [:]
    var nextWaiter = 0
  }

  /// What one subscriber has seen. Its stream asks for one value at a time, so only one call
  /// reads or writes it at once.
  private final class Subscriber: @unchecked Sendable {
    var seenVersion: Int?
  }

  private let state: OSAllocatedUnfairLock<State>

  init(_ value: OrgDirectory? = nil) {
    state = OSAllocatedUnfairLock(initialState: State(value: value))
  }

  /// The flow's `value`.
  var value: OrgDirectory? { state.withLock { $0.value } }

  /// How many subscribers are waiting for a new value.
  var parkedCount: Int { state.withLock { $0.waiters.count } }

  /// The flow's `value = directory`: wakes every subscriber unless the value is unchanged.
  func set(_ directory: OrgDirectory?) {
    let woken = state.withLock { state -> [CheckedContinuation<Void, Never>] in
      guard state.value != directory else { return [] }
      state.value = directory
      state.version += 1
      let waiters = Array(state.waiters.values)
      state.waiters = [:]
      return waiters
    }
    for continuation in woken { continuation.resume() }
  }

  /// A new subscription: the repository's `observeDirectory()`.
  func stream() -> AsyncStream<OrgDirectory?> {
    let subscriber = Subscriber()
    return AsyncStream(unfolding: { [self] in
      while !Task.isCancelled {
        let (value, version) = state.withLock { ($0.value, $0.version) }
        if subscriber.seenVersion != version {
          subscriber.seenVersion = version
          return .some(value)
        }
        await park(after: version)
      }
      return nil
    })
  }

  private func park(after version: Int) async {
    let id = state.withLock { state -> Int in
      state.nextWaiter += 1
      return state.nextWaiter
    }
    await withTaskCancellationHandler {
      await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in
        let resumeNow = state.withLock { state -> Bool in
          if state.version != version || Task.isCancelled { return true }
          state.waiters[id] = continuation
          return false
        }
        if resumeNow { continuation.resume() }
      }
    } onCancel: {
      let continuation = state.withLock { $0.waiters.removeValue(forKey: id) }
      continuation?.resume()
    }
  }
}

/// Runs `viewModel`'s jobs until the only ones left wait on `feed`, moving `clock` to the next
/// deadline whenever every other job is asleep on it: kotlinx-coroutines-test's
/// `advanceUntilIdle()` for a view model that observes a hot directory, whose observation never
/// ends. It waits until that holds, or for at most `timeout`.
///
/// - Returns: false when the time ran out first.
@MainActor
@discardableResult
func settle(
  _ viewModel: BaseViewModel,
  feed: DirectoryFeed,
  clock: TestClock? = nil,
  timeout: Duration = .seconds(60)
) async -> Bool {
  let deadline = ContinuousClock.now.advanced(by: timeout)
  while ContinuousClock.now < deadline {
    if Task.isCancelled { return false }
    let busy = viewModel.runningJobCount - feed.parkedCount
    let sleepers = clock?.sleeperCount ?? 0
    if busy <= 0 && sleepers == 0 { return true }
    if let clock, sleepers > 0, sleepers >= busy, let next = clock.nextDeadline {
      clock.advance(to: next)
    }
    await Task.yield()
  }
  return false
}

/// Runs `viewModel`'s jobs until every job left either waits on `feed` or is asleep on `clock`,
/// without moving it: kotlinx-coroutines-test's `runCurrent()` for a view model that observes a
/// hot directory. It waits until that holds, or for at most `timeout`.
///
/// - Returns: false when the time ran out first.
@MainActor
@discardableResult
func runCurrent(
  _ viewModel: BaseViewModel,
  feed: DirectoryFeed,
  clock: TestClock,
  timeout: Duration = .seconds(60)
) async -> Bool {
  let deadline = ContinuousClock.now.advanced(by: timeout)
  while ContinuousClock.now < deadline {
    if Task.isCancelled { return false }
    if clock.sleeperCount >= viewModel.runningJobCount - feed.parkedCount { return true }
    await Task.yield()
  }
  return false
}

/// Every event a view model sends, in order, as Android's tests verify the navigation handler.
@MainActor
final class EventLog<Event: Sendable> {
  private(set) var events: [Event] = []
  private(set) var isFinished = false

  init(_ stream: AsyncStream<Event>) {
    Task { @MainActor in
      for await event in stream {
        self.events.append(event)
      }
      self.isFinished = true
    }
  }

  /// Waits until `count` events are in the log, as Android's `advanceUntilIdle()` lets the
  /// collector take them.
  func waitFor(count: Int) async -> Bool {
    await waitUntil { events.count >= count }
  }

  /// Waits for the log to end, after the test has let the view model go.
  func waitForEnd() async -> Bool {
    await waitUntil { isFinished }
  }
}

/// The directory documents and organisations of Android's whistle tests.
enum WhistleFixtures {
  static func directory(_ orgs: [Organization]) -> OrgDirectory {
    OrgDirectory(
      version: 1, generatedAt: "2026-08-23T10:00:00Z", expiresAt: 1_790_071_200_000, orgs: orgs,
      keyId: "anchor-1")
  }

  static func organization(
    id: String,
    name: String = "Demo News",
    description: String = "An investigative desk covering public procurement.",
    kind: String = "media",
    topics: [String] = ["corruption"],
    did: String = "did:peer:opener",
    logoUrl: String? = nil,
    website: String? = nil,
    verified: Bool = true,
    verification: OrganizationVerification? = nil,
    languages: [String] = ["en", "sr"],
    countries: [String] = [],
    responseTimeHint: String? = nil,
    active: Bool = true,
    policyUrl: String? = nil,
    retentionDays: Int? = nil
  ) -> Organization {
    Organization(
      id: id,
      name: name,
      description: description,
      kind: kind,
      topics: topics,
      did: did,
      logoUrl: logoUrl,
      website: website,
      verified: verified,
      verification: verification,
      languages: languages,
      countries: countries,
      responseTimeHint: responseTimeHint,
      active: active,
      policyUrl: policyUrl,
      retentionDays: retentionDays
    )
  }
}
