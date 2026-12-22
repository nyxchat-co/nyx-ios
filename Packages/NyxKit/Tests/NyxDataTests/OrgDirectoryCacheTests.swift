import Foundation
import NyxFixtures
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxData

/// `OrgDirectoryCache` over a folder of its own, with the real verifier and the fixture signed under
/// the shipped trust anchor: the port of nyx-android's `OrgDirectoryCacheTest`, with the folder's
/// file protection and backup exclusion, which Android's `filesDir` gives without asking.
///
/// The one that matters is "a tampered cache is discarded". App storage is not a trust boundary
/// (on a jailbroken or backed-up device it is writable), so the signature has to be checked on the
/// way out as well as on the way in. Without that, an attacker who can write one file gets to
/// choose which DID a source's first message is encrypted for.
@Suite(.timeLimit(.minutes(1)))
struct OrgDirectoryCacheTests {
  private static let origin = "https://mediator.example.org"
  private static let etag = "\"sha256:2b1c0f\""
  private static let fetchedAt: Int64 = 1_700_000_000_000

  private let temporaryFolder: TemporaryFolder
  private let cacheDir: URL
  private let verifier = SignedDirectoryVerifier()

  init() {
    temporaryFolder = TemporaryFolder("OrgDirectoryCacheTests")
    cacheDir = temporaryFolder.url.appending(path: "directory", directoryHint: .isDirectory)
  }

  private var cache: OrgDirectoryCache {
    OrgDirectoryCache(
      originConfig: MediatorOriginConfig(origin: Self.origin), cacheDirectory: cacheDir)
  }

  @Test("should return nothing when there is no cached document")
  func returnsNothingWhenEmpty() async {
    #expect(await cache.load() == nil)
  }

  @Test("should round-trip a verified document with its ETag")
  func roundTrips() async throws {
    // Given
    let document = try verify(DirectoryFixture.directoryBody())

    // When
    await cache.store(document, etag: Self.etag, fetchedAt: Self.fetchedAt)
    let loaded = try #require(await cache.load())

    // Then
    #expect(loaded.etag == Self.etag)
    #expect(loaded.fetchedAt == Self.fetchedAt)
    #expect(loaded.document.directory.version == 7)
    #expect(loaded.document.directory.orgs.map(\.id) == ["org_demo_news", "org_zero"])
  }

  @Test("should load a document past its expiry, for the threads that are already open")
  func loadsAnExpiredDocument() async throws {
    await cache.store(
      try verify(DirectoryFixture.directoryBody()), etag: Self.etag, fetchedAt: Self.fetchedAt)

    let loaded = try #require(await cache.load())

    // The fixture expired on 2026-09-22 and the system clock only moves on
    let directory = loaded.document.directory
    #expect(directory.isExpired(nowMillis: SystemClock().currentTimeMillis))
    #expect(directory.orgs.map(\.id) == ["org_demo_news", "org_zero"])
  }

  @Test("should create the cache folder on first write")
  func createsFolder() async throws {
    // Given a folder that does not exist yet
    #expect(!exists(cacheDir))

    // When
    await cache.store(
      try verify(DirectoryFixture.directoryBody()), etag: Self.etag, fetchedAt: Self.fetchedAt)

    // Then
    #expect(isFile(file("directory.json")))
  }

  @Test("should discard a cached document that has been tampered with")
  func discardsTampered() async throws {
    // Given a cache someone edited on disk after it was written
    await cache.store(
      try verify(DirectoryFixture.directoryBody()), etag: Self.etag, fetchedAt: Self.fetchedAt)
    let documentFile = file("directory.json")
    let text = try String(contentsOf: documentFile, encoding: .utf8)
    try Data(
      text.replacingOccurrences(
        of: "did:peer:2.Ez6LSghwSE437", with: "did:peer:2.Ez6LSattacker0000"
      )
      .utf8
    ).write(to: documentFile)

    // When
    let loaded = await cache.load()

    // Then it is neither returned nor left behind to be re-checked every launch
    #expect(loaded == nil)
    #expect(!exists(documentFile))
  }

  @Test("should discard a cached document that is truncated")
  func discardsTruncated() async throws {
    // Given
    await cache.store(
      try verify(DirectoryFixture.directoryBody()), etag: Self.etag, fetchedAt: Self.fetchedAt)
    let documentFile = file("directory.json")
    let text = try String(contentsOf: documentFile, encoding: .utf8)
    try Data(AndroidText.prefix(text, utf16Units: 100).utf8).write(to: documentFile)

    // When / Then
    #expect(await cache.load() == nil)
  }

  @Test("should replace a previously cached document")
  func replaces() async throws {
    // Given the full directory cached
    await cache.store(
      try verify(DirectoryFixture.directoryBody()), etag: Self.etag, fetchedAt: Self.fetchedAt)

    // When the single-entry document replaces it
    await cache.store(
      try verify(DirectoryFixture.entryBody()), etag: "\"sha256:other\"",
      fetchedAt: Self.fetchedAt + 1)

    // Then
    let loaded = await cache.load()
    #expect(loaded?.document.directory.orgs.map(\.id) == ["org_demo_news"])
    #expect(loaded?.etag == "\"sha256:other\"")
  }

  @Test("should leave no temporary file behind after a write")
  func leavesNoTemporaryFile() async throws {
    // Given / When
    await cache.store(
      try verify(DirectoryFixture.directoryBody()), etag: Self.etag, fetchedAt: Self.fetchedAt)

    // Then a reader can never observe a half-written document
    #expect(!exists(file("directory.json.tmp")))
    #expect(!exists(file("directory.meta.json.tmp")))
  }

  @Test("should survive a metadata file that is not readable JSON")
  func survivesBadMetadata() async throws {
    // Given a good document next to a corrupted meta file
    await cache.store(
      try verify(DirectoryFixture.directoryBody()), etag: Self.etag, fetchedAt: Self.fetchedAt)
    try Data("{not json".utf8).write(to: file("directory.meta.json"))

    // When
    let loaded = try #require(await cache.load())

    // Then the document still loads; it simply revalidates unconditionally next time
    #expect(loaded.etag == nil)
    #expect(loaded.fetchedAt == 0)
  }

  @Test("should clear both files")
  func clearsBothFiles() async throws {
    // Given
    await cache.store(
      try verify(DirectoryFixture.directoryBody()), etag: Self.etag, fetchedAt: Self.fetchedAt)

    // When
    await cache.clear()

    // Then
    #expect(!exists(file("directory.json")))
    #expect(!exists(file("directory.meta.json")))
    #expect(await cache.load() == nil)
  }

  // MARK: iOS only

  @Test(
    """
    the folder gets completeUntilFirstUserAuthentication and the backup exclusion, and each file \
    is made with that protection
    """)
  func protectsFolderAndFiles() async throws {
    let fileManager = RecordingFileManager()
    let cache = OrgDirectoryCache(
      cacheDirectory: cacheDir, verifier: verifier,
      originConfig: MediatorOriginConfig(origin: Self.origin), fileManager: fileManager,
      log: NyxLog(.whistles))

    await cache.store(
      try verify(DirectoryFixture.directoryBody()), etag: Self.etag, fetchedAt: Self.fetchedAt)

    // Each file is made under its temporary name and renamed into place, which keeps its class
    let folder = cacheDir.path(percentEncoded: false)
    #expect(
      fileManager.requests == [
        .init(path: folder, protection: .completeUntilFirstUserAuthentication),
        .init(path: folder, protection: .completeUntilFirstUserAuthentication),
        .init(
          path: file("directory.json.tmp").path(percentEncoded: false),
          protection: .completeUntilFirstUserAuthentication),
        .init(
          path: file("directory.meta.json.tmp").path(percentEncoded: false),
          protection: .completeUntilFirstUserAuthentication),
      ])
    #expect(isFile(file("directory.json")) && isFile(file("directory.meta.json")))
    #expect(!exists(file("directory.json.tmp")) && !exists(file("directory.meta.json.tmp")))
    #expect(await cache.load()?.etag == Self.etag)
    let values = try cacheDir.resourceValues(forKeys: [.isExcludedFromBackupKey])
    #expect(values.isExcludedFromBackup == true)
    #expect(OrgDirectoryCache.fileProtection == .completeUntilFirstUserAuthentication)
    #expect(
      OrgDirectoryCache.applicationSupportDirectory
        == URL.applicationSupportDirectory.appending(path: "directory", directoryHint: .isDirectory)
    )
  }

  @Test("a cache with no origin configured reads back nothing, and a write is still kept")
  func noOriginLoadsNothing() async throws {
    await cache.store(
      try verify(DirectoryFixture.directoryBody()), etag: Self.etag, fetchedAt: Self.fetchedAt)

    let unconfigured = OrgDirectoryCache(
      originConfig: MediatorOriginConfig(origin: nil), cacheDirectory: cacheDir)

    #expect(await unconfigured.load() == nil)
    #expect(isFile(file("directory.json")))
  }

  @Test("a document that no longer verifies is logged as a security event, without the DID")
  func logsDiscard() async throws {
    let logs = RecordingLogSink()
    let cache = OrgDirectoryCache(
      cacheDirectory: cacheDir, verifier: verifier,
      originConfig: MediatorOriginConfig(origin: Self.origin), fileManager: .default,
      log: logs.log(.whistles))
    await cache.store(
      try verify(DirectoryFixture.directoryBody()), etag: Self.etag, fetchedAt: Self.fetchedAt)
    let documentFile = file("directory.json")
    let text = try String(contentsOf: documentFile, encoding: .utf8)
    try Data(
      text.replacingOccurrences(
        of: "did:peer:2.Ez6LSghwSE437", with: "did:peer:2.Ez6LSattacker0000"
      )
      .utf8
    ).write(to: documentFile)

    #expect(await cache.load() == nil)

    let security = logs.entries.filter {
      $0.category == "SECURITY_\(NyxLog.Category.whistles.name)"
    }
    #expect(security.count == 1)
    #expect(security.first?.message.hasPrefix("Cached directory no longer verifies") == true)
    #expect(!logs.messages.contains { $0.contains("did:peer") })
  }

  private func verify(_ body: String) throws -> VerifiedDirectoryDocument {
    try verifier.verify(
      bodyBytes: Data(body.utf8), mediatorOrigin: Self.origin, minVersion: 0, freshAt: nil)
  }

  private func file(_ name: String) -> URL {
    cacheDir.appending(path: name, directoryHint: .notDirectory)
  }

  private func exists(_ url: URL) -> Bool {
    FileManager.default.fileExists(atPath: url.path(percentEncoded: false))
  }

  private func isFile(_ url: URL) -> Bool {
    var isDirectory: ObjCBool = false
    return FileManager.default.fileExists(
      atPath: url.path(percentEncoded: false), isDirectory: &isDirectory) && !isDirectory.boolValue
  }
}
