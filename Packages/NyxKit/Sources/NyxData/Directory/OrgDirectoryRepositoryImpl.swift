import NyxDomain
import NyxFoundation
import NyxProtocol
import NyxSecurity
import os

/// The signed organisation directory, cached on disk and verified on every hop
/// (`docs/protocols/whistles.md`, "Signed directory").
///
/// The whole list is always fetched: the mediator never learns which entry a device cares about
/// until a whistle is actually opened, so there is no search endpoint to call and filtering happens
/// in the UI over the verified list.
///
/// ### Rollback protection
///
/// The highest version this device has ever verified is the floor every fetch is checked against,
/// so a mediator replaying an older, still validly signed, document cannot resurrect an
/// organisation that has since been suspended.
///
/// That floor is held in two places and the effective value is the higher of them: the highest
/// version this process has verified, from the cached document or a fetch, and `SecurePreferences`
/// (Android's EncryptedSharedPreferences). The preference is what makes the guarantee real. The
/// cache is a plain file in app storage, so anyone who can delete it could otherwise reset the
/// floor to zero and reopen exactly the window this exists to close. The preference is only ever
/// raised, never lowered.
///
/// A floor that cannot be read, as the Keychain refuses before the first unlock, is never taken as
/// zero: the fetch it would guard answers `directoryUnavailable` instead. A floor that cannot be
/// raised, as the Keychain refuses a write while the device is locked, is logged and still guards
/// every later fetch in this process; the next raise writes it again. The document that verified is
/// still the answer.
///
/// Both calls answer with a result, never a throw: a caller cancelled while one waits for the lock
/// or the network gets its `directoryUnavailable` with the `CancellationError` as its cause.
///
/// ### Expiry
///
/// A fetched document past its signed `expires_at` is refused with `directoryExpired`: it is not
/// cached and does not raise the floor. `refresh(force:)` never answers with an expired document,
/// a cached one included, but `observeDirectory()` keeps emitting the last good list, because
/// threads that are already open read the organisation's DID from it.
public final class OrgDirectoryRepositoryImpl: OrgDirectoryRepository {
  /// `docs/protocols/whistles.md`, "Signed directory": revalidate at most every 15 minutes unless
  /// forced.
  static let refreshThrottleMillis: Int64 = 15 * 60 * 1_000

  private struct State: Sendable {
    var seeded = false
    var etag: String?
    var lastRefreshAt: Int64 = 0
    /// The highest version this process has verified, whether or not the preference took it.
    var verifiedFloor: Int64 = 0
  }

  private let dataSource: any DirectoryFetching
  private let cache: any DirectoryCaching
  private let userPreferences: SecurePreferences
  private let clock: any NyxClock
  private let log: NyxLog
  private let onFetched: @Sendable () -> Void

  private let directory = StateCell<OrgDirectory?>(nil)

  /// Guards the seed from the cache and the refresh, so two collectors cannot race the cache.
  private let mutex = AsyncLock()

  private let state = OSAllocatedUnfairLock(initialState: State())

  /// The repository over `dataSource` and `cache`, keeping the rollback floor in
  /// `userPreferences`; `clock` gives the times of the throttle.
  public convenience init(
    dataSource: OrgDirectoryDataSource,
    cache: OrgDirectoryCache,
    userPreferences: SecurePreferences,
    clock: any NyxClock = SystemClock(),
    onFetched: @escaping @Sendable () -> Void = {}
  ) {
    self.init(
      dataSource: dataSource as any DirectoryFetching, cache: cache as any DirectoryCaching,
      userPreferences: userPreferences, clock: clock, log: NyxLog(.whistles),
      onFetched: onFetched)
  }

  init(
    dataSource: any DirectoryFetching,
    cache: any DirectoryCaching,
    userPreferences: SecurePreferences,
    clock: any NyxClock,
    log: NyxLog,
    onFetched: @escaping @Sendable () -> Void = {}
  ) {
    self.onFetched = onFetched
    self.dataSource = dataSource
    self.cache = cache
    self.userPreferences = userPreferences
    self.clock = clock
    self.log = log
  }

  /// The last verified directory.
  ///
  /// Seeded from disk on the first subscription rather than in the initializer: reading and
  /// re-verifying a document is real work, and a user who never opens the directory screen should
  /// never pay for it. Each stream seeds before its first value, as Android's `onStart` does, and
  /// then gives the current value and every change, the latest one when it reads slowly.
  public func observeDirectory() -> AsyncStream<OrgDirectory?> {
    let (stream, continuation) = AsyncStream.makeStream(
      of: OrgDirectory?.self, bufferingPolicy: .bufferingNewest(1))
    let task = Task {
      await seedFromCache()
      for await value in directory.observe() { continuation.yield(value) }
      continuation.finish()
    }
    continuation.onTermination = { _ in task.cancel() }
    return stream
  }

  public func refresh(force: Bool) async -> AppResult<OrgDirectory> {
    await seedFromCache()

    do {
      return try await mutex.withLock { await refreshLocked(force: force) }
    } catch {
      return Self.cancelled()
    }
  }

  /// `refresh(force:)` once the lock is held.
  private func refreshLocked(force: Bool) async -> AppResult<OrgDirectory> {
    let now = clock.currentTimeMillis
    let cached = directory.value
    let (etag, lastRefreshAt) = state.withLock { ($0.etag, $0.lastRefreshAt) }

    if !force, let cached, !cached.isExpired(nowMillis: now),
      now - lastRefreshAt < Self.refreshThrottleMillis
    {
      // Inside the window the cached document *is* the answer caps revalidation at once
      // every 15 minutes unless the user asks for it. An expired one is not an answer, so it goes
      // back to the mediator whatever the window says.
      return .success(cached)
    }

    let floor: Int64
    do {
      floor = try rollbackFloor()
    } catch {
      return .error(error)
    }

    switch await dataSource.fetchDirectory(etag: etag, minVersion: floor) {
    case .success(.notModified):
      state.withLock { $0.lastRefreshAt = now }
      guard let cached else {
        return .error(
          .directoryUnavailable(message: "Directory unchanged but nothing is cached"))
      }
      if cached.isExpired(nowMillis: now) { return .error(.directoryExpired()) }
      return .success(cached)

    case .success(.fetched(let document, let fetchedEtag)):
      state.withLock { state in
        state.etag = fetchedEtag
        state.lastRefreshAt = now
      }
      raiseRollbackFloor(document.directory.version)
      await cache.store(document, etag: fetchedEtag, fetchedAt: now)
      onFetched()
      directory.value = document.directory
      log.debug("Directory refreshed to version \(document.directory.version)")
      return .success(document.directory)

    case .error(let error):
      return .error(error)

    case .loading:
      return .error(.directoryUnavailable(message: "Unexpected loading state"))
    }
  }

  /// Re-fetches and verifies one entry immediately before a whistle opens.
  ///
  /// There is deliberately no cache fallback. This call exists to catch an organisation that was
  /// suspended since the list was cached, so answering it from the same stale list would defeat
  /// its only purpose (`docs/protocols/whistles.md`, "Signed directory").
  public func getOrganization(id: String) async -> AppResult<Organization> {
    await seedFromCache()
    let floor: Int64
    do {
      floor = try rollbackFloor()
    } catch {
      return .error(error)
    }
    return await dataSource.fetchOrganization(id, minVersion: floor)
  }

  /// Loads the cached document once per process, if there is one.
  ///
  /// A cache that no longer verifies has already been discarded by `OrgDirectoryCache.load()`;
  /// the repository simply starts empty in that case, but the persisted floor survives, so the
  /// next fetch is still protected. A caller cancelled while it waits for the lock leaves the seed
  /// to the next caller.
  private func seedFromCache() async {
    if state.withLock({ $0.seeded }) { return }
    try? await mutex.withLock {
      guard !state.withLock({ $0.seeded }) else { return }
      state.withLock { $0.seeded = true }

      guard let cached = await cache.load() else { return }
      state.withLock { state in
        state.etag = cached.etag
        state.lastRefreshAt = cached.fetchedAt
      }
      raiseRollbackFloor(cached.document.directory.version)
      directory.value = cached.document.directory
      log.debug("Seeded the directory from cache at version \(cached.document.directory.version)")
    }
  }

  /// The highest version this device has ever verified, from whichever source knows it: the
  /// persisted floor, or the highest version this process has verified when that is higher.
  ///
  /// - Throws: `directoryUnavailable` when the preference cannot be read.
  private func rollbackFloor() throws(AppError) -> Int64 {
    max(try persistedFloor(), state.withLock { $0.verifiedFloor })
  }

  /// The floor as the preference holds it.
  ///
  /// - Throws: `directoryUnavailable` when the preference cannot be read.
  private func persistedFloor() throws(AppError) -> Int64 {
    do {
      return try userPreferences.getLong(SecurePreferences.keyDirectoryMinVersion, defaultValue: 0)
    } catch {
      log.warning("Could not read the directory version floor")
      throw .directoryUnavailable(
        message: "Could not read the directory version floor", cause: error)
    }
  }

  /// Raises the floor to `version`; never lowers it.
  ///
  /// The process's own floor is raised first, so a version the preference will not take still
  /// guards every later fetch here. The preference is then raised to the highest version this
  /// process has verified, so one that refused an earlier raise catches up on this one.
  private func raiseRollbackFloor(_ version: Int64) {
    let floor = state.withLock { state in
      state.verifiedFloor = max(state.verifiedFloor, version)
      return state.verifiedFloor
    }
    guard let persisted = try? persistedFloor(), floor > persisted else { return }
    do {
      try userPreferences.saveLong(SecurePreferences.keyDirectoryMinVersion, floor)
    } catch {
      log.warning("Could not raise the directory version floor")
    }
  }

  /// The answer to a caller cancelled while it waited for the lock.
  private static func cancelled<T>() -> AppResult<T> {
    .error(
      .directoryUnavailable(
        message: "Could not reach the organisation directory", cause: CancellationError()))
  }
}
