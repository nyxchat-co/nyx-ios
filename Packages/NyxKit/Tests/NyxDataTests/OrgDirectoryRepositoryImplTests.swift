import Foundation
import NyxFoundation
import NyxProtocol
import NyxSecurity
import NyxTestSupport
import Testing

@testable import NyxData

/// `OrgDirectoryRepositoryImpl` over a scripted data source and cache, with the real encrypted
/// preferences on an in-memory Keychain and a clock that moves only when told to: caching,
/// throttling and rollback protection. The port of nyx-android's `OrgDirectoryRepositoryImplTest`,
/// case for case, with a floor the Keychain will not read or write, a cancelled caller, and a
/// stream that follows the refreshes.
///
/// Rollback is the one with teeth: the repository is the only place that remembers the highest
/// version this device has ever verified, and if it stops handing that number to the data source,
/// a mediator can replay an old but validly signed document to bring a suspended organisation back.
@Suite(.timeLimit(.minutes(1)))
struct OrgDirectoryRepositoryImplTests {
  private static let etag = "\"sha256:2b1c0f\""
  private static let floorKey = SecurePreferences.keyDirectoryMinVersion
  /// 2026-09-22T08:30:00Z, a day past the test clock.
  private static let expiresAt: Int64 = 1_790_065_800_000

  private let dataSource = FakeDirectoryFetching()
  private let cache = FakeDirectoryCaching()

  /// Stands in for the Keychain under the encrypted preferences, holding the rollback floor across
  /// "processes": the floor is only meaningful if a write is visible to the next read, and several
  /// tests below turn on exactly that.
  private let keychain = PreferencesKeychain()
  private let userPreferences: SecurePreferences
  private let clock = ManualClock(wallMillis: 1_790_000_000_000)
  private let logs = RecordingLogSink()

  init() {
    userPreferences = securePreferences(keychain)
  }

  private func repository() -> OrgDirectoryRepositoryImpl {
    OrgDirectoryRepositoryImpl(
      dataSource: dataSource, cache: cache, userPreferences: userPreferences, clock: clock,
      log: logs.log(.whistles))
  }

  // MARK: Seeding

  @Test("should emit nothing when there is no cached directory")
  func emitsNothingWithoutCache() async throws {
    // Given
    cache.answerLoad(nil)

    // When
    let emitted = try await firstDirectory(repository())

    // Then
    #expect(emitted == nil)
    #expect(dataSource.untouched)
  }

  @Test("should emit the cached directory on first subscription")
  func emitsCachedDirectory() async throws {
    // Given
    cache.answerLoad(cached(version: 7))

    // When
    let emitted = try await firstDirectory(repository())

    // Then the list renders offline, without a network call
    #expect(emitted?.version == 7)
    #expect(dataSource.untouched)
  }

  @Test("should read the cache once even across several subscriptions")
  func readsCacheOnce() async throws {
    // Given
    cache.answerLoad(cached(version: 7))
    let repository = repository()

    // When
    _ = try await firstDirectory(repository)
    _ = try await firstDirectory(repository)

    // Then re-verifying a document on every screen open is real work nobody asked for
    #expect(cache.loads == 1)
  }

  // MARK: Refresh

  @Test("should store and publish a freshly verified directory")
  func storesAndPublishes() async throws {
    // Given
    cache.answerLoad(nil)
    let document = document(version: 9)
    dataSource.answerDirectory(.success(.fetched(document, etag: Self.etag)))
    let repository = repository()

    // When
    let result = await repository.refresh(force: false)

    // Then
    #expect(result.successValue?.version == 9)
    #expect(try await firstDirectory(repository)?.version == 9)
    #expect(cache.stores.count == 1)
    #expect(cache.stores.first?.document.directory == document.directory)
    #expect(cache.stores.first?.etag == Self.etag)
    #expect(cache.stores.first?.fetchedAt == clock.currentTimeMillis)
  }

  @Test("should revalidate with the cached ETag")
  func revalidatesWithCachedEtag() async throws {
    // Given
    cache.answerLoad(cached(version: 7, etag: Self.etag))
    dataSource.answerDirectory(.success(.notModified))

    // When
    _ = await repository().refresh(force: true)

    // Then
    #expect(dataSource.directoryCalls.map(\.etag) == [Self.etag])
  }

  @Test("should keep the cached directory when the mediator reports not modified")
  func keepsCacheOnNotModified() async throws {
    // Given
    cache.answerLoad(cached(version: 7, etag: Self.etag))
    dataSource.answerDirectory(.success(.notModified))

    // When
    let result = await repository().refresh(force: true)

    // Then nothing is rewritten and the cached document is the answer
    #expect(result.successValue?.version == 7)
    #expect(cache.stores.isEmpty)
  }

  @Test("should skip a second refresh inside the throttle window")
  func skipsInsideThrottle() async throws {
    // Given a cache written just now
    cache.answerLoad(cached(version: 7, fetchedAt: clock.currentTimeMillis))
    let repository = repository()

    // When
    let result = await repository.refresh(force: false)

    // Then the whistles protocol caps revalidation at once every 15 minutes
    #expect(result.successValue?.version == 7)
    #expect(dataSource.untouched)
  }

  @Test("should refresh inside the throttle window when the user forces it")
  func forcedRefreshInsideThrottle() async throws {
    // Given
    cache.answerLoad(cached(version: 7, fetchedAt: clock.currentTimeMillis))
    dataSource.answerDirectory(.success(.fetched(document(version: 8), etag: Self.etag)))

    // When
    let result = await repository().refresh(force: true)

    // Then
    #expect(result.successValue?.version == 8)
  }

  @Test("should refresh once the throttle window has passed")
  func refreshesAfterThrottle() async throws {
    // Given a cache from an hour ago
    let anHourAgo = clock.currentTimeMillis - 60 * 60 * 1_000
    cache.answerLoad(cached(version: 7, fetchedAt: anHourAgo))
    dataSource.answerDirectory(.success(.fetched(document(version: 8), etag: Self.etag)))

    // When
    let result = await repository().refresh(force: false)

    // Then
    #expect(result.successValue?.version == 8)
  }

  @Test("should surface a fetch failure unchanged")
  func surfacesFetchFailure() async throws {
    // Given
    cache.answerLoad(nil)
    dataSource.answerDirectory(.error(.directoryUnavailable()))

    // When
    let result = await repository().refresh(force: false)

    // Then
    #expect(result.appError?.kind == .directoryUnavailable)
  }

  // MARK: Rollback protection

  @Test("should hand the cached version to the data source as the rollback floor")
  func handsCachedVersionAsFloor() async throws {
    // Given a device that has already verified version 7
    cache.answerLoad(cached(version: 7))
    dataSource.answerDirectory(.success(.notModified))

    // When
    _ = await repository().refresh(force: true)

    // Then anything older than 7 is refused before it can be rendered
    #expect(dataSource.directoryCalls.map(\.minVersion) == [7])
  }

  @Test("should raise the rollback floor after a newer document verifies")
  func raisesFloor() async throws {
    // Given
    cache.answerLoad(cached(version: 7))
    dataSource.answerDirectory(.success(.fetched(document(version: 9), etag: Self.etag)))
    let repository = repository()

    // When two forced refreshes happen back to back
    _ = await repository.refresh(force: true)
    _ = await repository.refresh(force: true)

    // Then the second one refuses anything below 9
    #expect(dataSource.directoryCalls.map(\.minVersion) == [7, 9])
  }

  @Test("should never lower the rollback floor")
  func neverLowersFloor() async throws {
    // Given a device at version 9 that is served an older document the data source accepted
    cache.answerLoad(cached(version: 9))
    dataSource.answerDirectory(.success(.fetched(document(version: 5), etag: Self.etag)))
    let repository = repository()

    // When
    _ = await repository.refresh(force: true)
    _ = await repository.refresh(force: true)

    // Then the floor stays at 9 rather than following the document down
    #expect(dataSource.directoryCalls.map(\.minVersion) == [9, 9])
  }

  @Test("should keep the rollback floor after the cache file is deleted")
  func keepsFloorWithoutCache() async throws {
    // Given a device that verified version 9 and then lost its cache: a restore onto a new
    // device, or anyone with file system access deleting one file
    cache.answerLoad(cached(version: 9))
    dataSource.answerDirectory(.success(.notModified))
    _ = await repository().refresh(force: true)

    // When a fresh repository starts with nothing on disk
    cache.answerLoad(nil)
    _ = await repository().refresh(force: true)

    // Then the floor survives in the encrypted preference, so the rollback window a deleted cache
    // would otherwise reopen stays shut
    #expect(dataSource.directoryCalls.map(\.minVersion) == [9, 9])
  }

  @Test("should persist the floor as soon as a newer document verifies")
  func persistsFloor() async throws {
    // Given
    cache.answerLoad(nil)
    dataSource.answerDirectory(.success(.fetched(document(version: 11), etag: Self.etag)))

    // When
    _ = await repository().refresh(force: true)

    // Then
    #expect(keychain.changedKeys == [[Self.floorKey]])
    #expect(keychain.values[Self.floorKey] == .integer(11))
  }

  @Test("should never write a lower floor than the one already stored")
  func neverWritesLowerFloor() async throws {
    // Given a stored floor of 9 and a fetch that somehow returns an older document
    cache.answerLoad(cached(version: 9))
    dataSource.answerDirectory(.success(.fetched(document(version: 5), etag: Self.etag)))

    // When
    _ = await repository().refresh(force: true)

    // Then
    #expect(!keychain.writes.contains { $0.values[Self.floorKey] == .integer(5) })
    #expect(keychain.values[Self.floorKey] == .integer(9))
  }

  @Test("should check a single entry against the persisted floor")
  func checksEntryAgainstPersistedFloor() async throws {
    // Given a stored floor with no cached document at all
    try userPreferences.saveLong(Self.floorKey, 12)
    cache.answerLoad(nil)
    dataSource.answerOrganization(.success(organization()))

    // When
    _ = await repository().getOrganization(id: "org_demo_news")

    // Then the pre-open check is protected from a replayed entry document too
    #expect(dataSource.organizationCalls == [.init(orgId: "org_demo_news", minVersion: 12)])
  }

  // MARK: Single entry

  @Test("should fetch a single entry live rather than answering from the cached list")
  func fetchesEntryLive() async throws {
    // Given a cached list that still says the organisation is fine
    cache.answerLoad(cached(version: 7))
    dataSource.answerOrganization(.success(organization()))

    // When
    let result = await repository().getOrganization(id: "org_demo_news")

    // Then the pre-open check is the whole point: it has to hit the network
    #expect(result.successValue?.id == "org_demo_news")
    #expect(dataSource.organizationCalls == [.init(orgId: "org_demo_news", minVersion: 7)])
  }

  @Test("should surface a single-entry failure rather than falling back to the cached list")
  func surfacesEntryFailure() async throws {
    // Given
    cache.answerLoad(cached(version: 7))
    dataSource.answerOrganization(.error(.directoryUnavailable()))

    // When
    let result = await repository().getOrganization(id: "org_demo_news")

    // Then an unreachable directory blocks the open; it never silently uses stale data
    #expect(result.appError?.kind == .directoryUnavailable)
  }

  // MARK: iOS only

  @Test(
    """
    a floor the Keychain will not read is never taken as zero: both calls answer unavailable \
    without fetching, and the cached version still guards the fetch once it reads again
    """)
  func unreadableFloor() async throws {
    cache.answerLoad(cached(version: 7))
    dataSource.answerDirectory(.success(.notModified))
    dataSource.answerOrganization(.success(organization()))
    keychain.refuseEverything(true)
    let repository = repository()

    let refreshed = await repository.refresh(force: true)
    let entry = await repository.getOrganization(id: "org_demo_news")

    for error in [refreshed.appError, entry.appError] {
      #expect(error?.kind == .directoryUnavailable)
      #expect(error?.message == "Could not read the directory version floor")
      #expect(error?.cause is KeychainError)
    }
    #expect(dataSource.untouched)
    // The seed still shows the cached list
    #expect(try await firstDirectory(repository)?.version == 7)

    // The seed could not fold version 7 into the preference, yet the next fetch is held to it
    keychain.refuseEverything(false)
    _ = await repository.refresh(force: true)
    #expect(dataSource.directoryCalls.map(\.minVersion) == [7])
  }

  @Test(
    """
    a floor the Keychain will not raise is logged, the verified document is the answer, the \
    version still guards every later fetch in the process, and the next raise writes it
    """)
  func unwritableFloor() async throws {
    cache.answerLoad(nil)
    dataSource.answerDirectory(.success(.fetched(document(version: 11), etag: Self.etag)))
    dataSource.answerOrganization(.success(organization()))
    keychain.refuseWrites { _ in true }
    let repository = repository()

    let result = await repository.refresh(force: true)

    #expect(result.successValue?.version == 11)
    #expect(keychain.values[Self.floorKey] == nil)
    #expect(logs.messages(at: .warning) == ["Could not raise the directory version floor"])
    #expect(cache.stores.count == 1)

    // A forced refresh and a pre-open check later in the process, against a mediator replaying
    // version 5: both are held to 11
    dataSource.answerDirectory(.success(.fetched(document(version: 5), etag: Self.etag)))
    _ = await repository.refresh(force: true)
    _ = await repository.getOrganization(id: "org_demo_news")
    #expect(dataSource.directoryCalls.map(\.minVersion) == [0, 11])
    #expect(dataSource.organizationCalls.map(\.minVersion) == [11])

    // Once the Keychain takes writes again, the next raise writes the highest version verified,
    // not the one it was handed
    keychain.refuseWrites { _ in false }
    _ = await repository.refresh(force: true)
    #expect(keychain.values[Self.floorKey] == .integer(11))
  }

  @Test(
    """
    the throttle runs on the injected clock: 15 minutes after the last fetch, and after a \
    not-modified answer
    """)
  func throttleWindow() async throws {
    cache.answerLoad(cached(version: 7, fetchedAt: clock.currentTimeMillis))
    dataSource.answerDirectory(.success(.notModified))
    let repository = repository()

    clock.advance(by: .milliseconds(OrgDirectoryRepositoryImpl.refreshThrottleMillis - 1))
    _ = await repository.refresh(force: false)
    #expect(dataSource.untouched)

    clock.advance(by: .milliseconds(1))
    _ = await repository.refresh(force: false)
    #expect(dataSource.directoryCalls.count == 1)

    // The not-modified answer counts as a fetch
    clock.advance(by: .milliseconds(OrgDirectoryRepositoryImpl.refreshThrottleMillis - 1))
    _ = await repository.refresh(force: false)
    #expect(dataSource.directoryCalls.count == 1)
    #expect(OrgDirectoryRepositoryImpl.refreshThrottleMillis == 15 * 60 * 1_000)
  }

  @Test("not modified with nothing cached is unavailable, not an empty directory")
  func notModifiedWithoutCache() async throws {
    cache.answerLoad(nil)
    dataSource.answerDirectory(.success(.notModified))

    let result = await repository().refresh(force: true)

    #expect(result.appError?.kind == .directoryUnavailable)
    #expect(result.appError?.message == "Directory unchanged but nothing is cached")
  }

  @Test(
    """
    an expired cached directory is not the answer of a refresh, neither inside the throttle \
    window nor under a not-modified answer, and the stream keeps giving it
    """)
  func expiredCacheIsNotAnAnswer() async throws {
    let pastSkew = clock.currentTimeMillis - 24 * 60 * 60 * 1_000 - 1
    cache.answerLoad(
      cached(version: 7, fetchedAt: clock.currentTimeMillis, expiresAt: pastSkew))
    dataSource.answerDirectory(.success(.notModified))
    let repository = repository()

    let result = await repository.refresh(force: false)

    #expect(result.appError?.kind == .directoryExpired)
    #expect(dataSource.directoryCalls.count == 1)
    #expect(try await firstDirectory(repository)?.version == 7)
  }

  @Test("an expired fetch is not cached, keeps the last good list and leaves the floor where it is")
  func expiredFetch() async throws {
    cache.answerLoad(cached(version: 7))
    dataSource.answerDirectory(.error(.directoryExpired()))
    let repository = repository()

    let result = await repository.refresh(force: true)

    #expect(result.appError?.kind == .directoryExpired)
    #expect(cache.stores.isEmpty)
    #expect(try await firstDirectory(repository)?.version == 7)
    #expect(keychain.values[Self.floorKey] == .integer(7))
  }

  @Test(
    """
    a caller cancelled while another refresh holds the lock gets unavailable with the \
    cancellation as its cause, and the running refresh finishes
    """)
  func cancellation() async throws {
    cache.answerLoad(nil)
    let gate = TestGate()
    let document = document(version: 9)
    dataSource.answerDirectory {
      try? await gate.wait()
      return .success(.fetched(document, etag: Self.etag))
    }
    let repository = repository()

    let running = Task { await repository.refresh(force: true) }
    try #require(await waitUntil { dataSource.directoryCalls.count == 1 })
    let waiting = Task { await repository.refresh(force: true) }
    waiting.cancel()
    let cancelled = await waiting.value
    gate.open()
    let finished = await running.value

    #expect(cancelled.appError?.kind == .directoryUnavailable)
    #expect(cancelled.appError?.cause is CancellationError)
    #expect(finished.successValue?.version == 9)
    #expect(dataSource.directoryCalls.count == 1)
  }

  @Test("the stream gives the current directory first, then each refresh's")
  func streamFollowsRefreshes() async throws {
    cache.answerLoad(cached(version: 7))
    dataSource.answerDirectory(.success(.fetched(document(version: 9), etag: Self.etag)))
    let repository = repository()
    var directories = repository.observeDirectory().makeAsyncIterator()

    let first = await directories.next()
    _ = await repository.refresh(force: true)
    let second = await directories.next()

    #expect(first??.version == 7)
    #expect(second??.version == 9)
  }

  // MARK: Fixtures

  /// The first directory `repository`'s stream gives: Kotlin's `observeDirectory().first()`.
  private func firstDirectory(_ repository: OrgDirectoryRepositoryImpl) async throws
    -> OrgDirectory?
  {
    var directories = repository.observeDirectory().makeAsyncIterator()
    return try #require(await directories.next())
  }

  private func organization(id: String = "org_demo_news", active: Bool = true) -> Organization {
    Organization(
      id: id, name: "Demo News", description: "", kind: "media", topics: [],
      did: "did:peer:2.Ez6LSdemo",
      logoUrl: nil, website: nil, verified: true, verification: nil, languages: [], countries: [],
      responseTimeHint: nil, active: active, policyUrl: nil, retentionDays: nil)
  }

  private func directory(version: Int64, expiresAt: Int64 = Self.expiresAt) -> OrgDirectory {
    OrgDirectory(
      version: version, generatedAt: "2026-08-23T08:30:00Z", expiresAt: expiresAt,
      orgs: [organization()], keyId: "nyx-dir-dev-2026")
  }

  private func document(version: Int64, expiresAt: Int64 = Self.expiresAt)
    -> VerifiedDirectoryDocument
  {
    VerifiedDirectoryDocument(
      directory: directory(version: version, expiresAt: expiresAt), rawBytes: Data())
  }

  private func cached(
    version: Int64, etag: String? = OrgDirectoryRepositoryImplTests.etag, fetchedAt: Int64 = 0,
    expiresAt: Int64 = Self.expiresAt
  ) -> CachedDirectory {
    CachedDirectory(
      document: document(version: version, expiresAt: expiresAt), etag: etag, fetchedAt: fetchedAt)
  }
}
