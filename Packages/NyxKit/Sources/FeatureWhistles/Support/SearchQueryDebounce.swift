import NyxDomain

/// A search query as Android's Whistles view models feed it to their lists: a
/// `MutableStateFlow<String>` through `debounce(...)` and `distinctUntilChanged()`.
///
/// `set(_:)` is the flow's `value =`: a query equal to the current one, code unit for code unit,
/// changes nothing, as a state flow drops it. Each new query restarts the wait, of
/// `timeout(query)`, and the query that outlasts its wait comes out through `onQuery`, unless it
/// equals the last one that did. A wait of zero lets the query through at once, as Kotlin's
/// `debounce` emits a value whose timeout is 0 without waiting. Nothing comes out before
/// `start(launch:onQuery:)`, the collector's start, which puts the flow's current value through
/// first.
///
/// The wait runs as a job of the view model, through `launch`, on the view model's clock, so a
/// test's `advanceUntilIdle` sees it and moves the clock past it.
@MainActor
final class SearchQueryDebounce {
  /// Starts a job of the view model, or answers nil once the view model is gone.
  typealias Launch = @MainActor (@escaping @MainActor () async throws -> Void) -> Task<Void, Never>?

  private let clock: any Clock<Duration>
  private let timeout: (String) -> Duration
  private var launch: Launch?
  private var onQuery: (@MainActor (String) -> Void)?
  private var job: Task<Void, Never>?

  /// The flow's value.
  private(set) var query = ""

  /// The last query that came out, nil before the first.
  private(set) var debouncedQuery: String?

  /// `timeout` is the wait for a query, Kotlin's `debounce { timeout }`.
  init(clock: any Clock<Duration>, timeout: @escaping (String) -> Duration) {
    self.clock = clock
    self.timeout = timeout
  }

  /// Starts collecting: the current query goes through first, as a state flow hands its collector
  /// its value. Later calls do nothing.
  func start(launch: @escaping Launch, onQuery: @escaping @MainActor (String) -> Void) {
    guard self.launch == nil else { return }
    self.launch = launch
    self.onQuery = onQuery
    schedule(query)
  }

  /// The flow's `value = query`.
  func set(_ query: String) {
    guard !KotlinText.equals(query, self.query) else { return }
    self.query = query
    if launch != nil {
      schedule(query)
    }
  }

  /// Drops the wait in progress, if any, and waits for `query`.
  private func schedule(_ query: String) {
    job?.cancel()
    job = nil
    let wait = timeout(query)
    guard wait > .zero else {
      emit(query)
      return
    }
    job = launch?({ [weak self, clock] in
      try await clock.sleep(for: wait, tolerance: nil)
      // A newer query may have dropped this wait after the clock let it go.
      try Task.checkCancellation()
      self?.emit(query)
    })
  }

  /// `distinctUntilChanged()`: lets `query` out unless it is the last one that came out.
  private func emit(_ query: String) {
    if let debouncedQuery, KotlinText.equals(debouncedQuery, query) { return }
    debouncedQuery = query
    onQuery?(query)
  }
}
