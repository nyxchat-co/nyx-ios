import Foundation
import NyxData
import NyxDomain
import NyxFoundation
import NyxL10n
import NyxNetwork
import NyxPersistence
import NyxProtocol
import NyxPushCore
import NyxSecurity
import NyxShareCore

#if DEBUG
  /// What the UI tests (`NyxUITests`) ask of a launch, read from the process's launch arguments and
  /// environment. A launch with none of them, which is every launch outside the UI tests, asks
  /// nothing: `current` is nil, and the app delegate starts the app as it always does.
  ///
  /// A launch with any of them runs over the platform with no mediator (`platform(_:for:)`),
  /// whatever mediator the build names, so neither the onboarding's Navia start nor a login dials
  /// one.
  ///
  /// - `uiTestArgument`: the UI tests pass it on every launch; alone, as at a relaunch, it asks for
  ///   nothing else.
  /// - `freshStartArgument`: the launch finds the app as a new install does. Before anything is
  ///   made, `emptyStorage()` removes what the app keeps in its container (Application Support,
  ///   Caches, Documents, tmp), the push state it shares with the extension and the language
  ///   picked in the app. The install's marker goes with Application Support, so the launch's
  ///   `InstallReset` then empties every Keychain service of the app, as it does on a new
  ///   install, and the app opens on Welcome.
  /// - `directoryEnvironmentKey`: a signed organisation directory, its bytes in base64. `prepare(_:)`
  ///   verifies it, stores it in the directory cache as fetched at `directoryClock`'s time, so the
  ///   repository, which reads that clock, serves it for 15 minutes without a fetch
  /// (`docs/protocols/whistles.md`, "Signed directory"), and builds the container's directory
  /// repository over that cache, read against `directoryOrigin`. Only a document
  /// `directoryVerifier` verifies is stored, and the cache verifies it again with it as it reads
  /// it: in a debug build, against the key the shared directory fixture is signed with.
  /// - `stagedShareArgument`: the launch finds a share the extension staged (a small picture and a
  ///   line of text), as `prepare(_:)` stages it before the process starts, and the signed-in
  ///   session holds one conversation to place it in (`seedSession(in:)`). A fresh start
  ///   empties what an earlier run staged.
  /// - `pinFailuresArgument` followed by a count: `prepare(_:)` raises the stored total of wrong
  ///   PINs to it, so the next lockout is the rung that total picks. It never lowers a count and
  ///   leaves a running lockout as it is.
  /// - `seedChatArgument`: once the PIN has opened the session's database, `prepare(_:)` stores a
  ///   one-to-one conversation with a peer and one message of the peer's (`seedPeerName`,
  ///   `seedPeerMessage`), so a UI test finds a chat to swipe a message in. The write waits for
  ///   the session the PIN builds, and never builds it itself.
  ///
  /// The hook is compiled into debug builds only, which the UI tests run: a release build has no
  /// `UITestLaunch`, so its app delegate reads no launch argument or environment variable of the
  /// hook and starts every launch as it always does.
  ///
  /// Nothing a UI test launch runs dials: the platform has no mediator, the directory repository
  /// fetches from no origin, and the origin its cache resolves the logos against is plain HTTP on
  /// the loopback address, which `OrgLogo` does not load.
  struct UITestLaunch: Sendable, Hashable {
    /// The launch argument of every UI test launch.
    static let uiTestArgument = "-NyxUITest"

    /// The launch argument of a fresh start.
    static let freshStartArgument = "-NyxUITestFreshStart"

    /// The launch argument of a launch that finds a staged share.
    static let stagedShareArgument = "-NyxUITestStagedShare"

    /// The text of the staged share.
    static let stagedShareText = "Shared from a UI test"

    /// The id and the name of the conversation the staged share can go into.
    static let shareTargetId = "uitest-share-target"
    static let shareTargetName = "Share Target"

    /// The launch argument whose next argument is the total of wrong PINs to raise the stored one
    /// to.
    static let pinFailuresArgument = "-NyxUITestPinFailures"

    /// The launch argument that seeds a conversation with one message of the peer's.
    /// (`stagedShareArgument` seeds the conversation its share can go into, by the same path.)
    static let seedChatArgument = "-NyxUITestSeedChat"

    /// The environment variable of the signed organisation directory, in base64.
    static let directoryEnvironmentKey = "NYX_UITEST_DIRECTORY"

    /// The id of the seeded conversation.
    static let seedConversationId = "uitest-conversation"

    /// The peer's name in the seeded conversation.
    static let seedPeerName = "Alice Johnson"

    /// The seeded message, the peer's.
    static let seedPeerMessage = "Lunch at noon?"

    /// How long the seed waits for the PIN to open the session, and how often it looks.
    static let seedTimeout: Duration = .seconds(120)
    static let seedPollInterval: Duration = .milliseconds(100)

    /// The origin the seeded directory is read against: its logos resolve to plain HTTP URLs on
    /// the loopback address, which `OrgLogo` never loads.
    static let directoryOrigin = "http://127.0.0.1"

    /// The time the seeded directory is read at: the fixture's `generated_at`
    /// (2026-08-23T08:30:00Z), a month before its `expires_at`. The system clock is past the
    /// fixture's expiry, so against it the seeded directory would read as expired.
    static let directoryClock: any NyxClock = ManualClock(wallMillis: 1_787_473_800_000)

    /// The highest total of wrong PINs `pinFailuresArgument` takes: far past the last rung of the
    /// ladder (`PinAttemptManager.lockoutDurations`).
    static let maxPinFailures = 1_000

    /// The name `AppContainer.orgDirectoryRepository` keeps its instance under in `Singles`: its
    /// own name, as `AppContainer.single` takes `#function`.
    static let directoryRepositoryKey = "orgDirectoryRepository"

    /// Whether the launch starts as a new install.
    var freshStart = false

    /// The total of wrong PINs to raise the stored one to, or nil.
    var pinFailures: Int?

    /// The signed organisation directory to seed, or nil.
    var directory: Data?

    /// Whether to seed a conversation with a message of the peer's.
    var seedChat = false
    /// Whether the launch finds a staged share.
    var stagedShare = false

    init(
      freshStart: Bool = false, pinFailures: Int? = nil, directory: Data? = nil,
      seedChat: Bool = false, stagedShare: Bool = false
    ) {
      self.freshStart = freshStart
      self.pinFailures = pinFailures
      self.directory = directory
      self.seedChat = seedChat
      self.stagedShare = stagedShare
    }

    /// What `arguments` and `environment` ask, or nil when they ask nothing. A count of wrong PINs
    /// that is not a whole number from 1 to `maxPinFailures`, and a directory that is not base64,
    /// are left out. `uiTestArgument` alone asks for what every UI test launch gets, and nothing
    /// else: `UITestLaunch()`.
    init?(arguments: [String], environment: [String: String]) {
      let uiTest = arguments.contains(Self.uiTestArgument)
      let freshStart = arguments.contains(Self.freshStartArgument)
      var pinFailures: Int?
      if let index = arguments.firstIndex(of: Self.pinFailuresArgument),
        arguments.indices.contains(index + 1),
        let count = Int(arguments[index + 1]), (1...Self.maxPinFailures).contains(count)
      {
        pinFailures = count
      }
      let directory = environment[Self.directoryEnvironmentKey].flatMap {
        Data(base64Encoded: $0)
      }
      let seedChat = arguments.contains(Self.seedChatArgument)
      let stagedShare = arguments.contains(Self.stagedShareArgument)
      guard
        uiTest || freshStart || pinFailures != nil || directory != nil || seedChat || stagedShare
      else {
        return nil
      }
      self.init(
        freshStart: freshStart, pinFailures: pinFailures, directory: directory,
        seedChat: seedChat, stagedShare: stagedShare)
    }

    /// What this process's launch asks, or nil when it asks nothing.
    static var current: UITestLaunch? {
      let process = ProcessInfo.processInfo
      return UITestLaunch(arguments: process.arguments, environment: process.environment)
    }

    // MARK: - Before the container

    /// `platform` for a launch that asks `launch`: with no mediator for a UI test launch, whatever
    /// mediator the build names, and as it is for any other launch.
    static func platform(_ platform: AppPlatform, for launch: UITestLaunch?) -> AppPlatform {
      guard launch != nil else { return platform }
      var offline = platform
      offline.endpoint = nil
      return offline
    }

    /// The directories of the app's container a fresh start empties.
    static var containerDirectories: [URL] {
      [.applicationSupportDirectory, .cachesDirectory, .documentsDirectory, .temporaryDirectory]
    }

    /// Empties the app's storage for a fresh start, before the app delegate makes anything: what
    /// the app keeps in its container, the push state it shares with the extension, the language
    /// picked in the app and the storage and backup reminder settings. Does nothing for a launch
    /// that is not a fresh start.
    func emptyStorage() {
      guard freshStart else { return }
      Self.emptyStorage(
        directories: Self.containerDirectories, pushState: PushStateStore.appGroup(),
        shareInbox: ShareInbox.appGroup(), clearLanguage: { L10n.preferredLanguage = nil },
        clearStorageSettings: { StoragePreferences().clear() })
    }

    /// Removes every item inside each of `directories`, the directories themselves kept, then
    /// clears `pushState` and `shareInbox` and calls `clearLanguage` and `clearStorageSettings`:
    /// the preferences file is not in the container's directories, so a reminder interval a test
    /// chose would otherwise outlive its fresh start. An item that cannot be removed is logged, by
    /// its error's type, and the rest still go.
    static func emptyStorage(
      directories: [URL], pushState: PushStateStore?, shareInbox: ShareInbox? = nil,
      clearLanguage: () -> Void, clearStorageSettings: () -> Void = {}
    ) {
      let log = NyxLog(.app)
      let files = FileManager.default
      for directory in directories {
        let items: [URL]
        do {
          items = try files.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
        } catch CocoaError.fileReadNoSuchFile {
          continue
        } catch {
          log.error("UI test fresh start: directory not read: \(errorTypeName(error))")
          continue
        }
        for item in items {
          do {
            try files.removeItem(at: item)
          } catch {
            log.error("UI test fresh start: item not removed: \(errorTypeName(error))")
          }
        }
      }
      do {
        try pushState?.clear()
      } catch {
        log.error("UI test fresh start: push state not cleared: \(errorTypeName(error))")
      }
      shareInbox?.discardAll()
      clearLanguage()
      clearStorageSettings()
    }

    // MARK: - After the container

    /// Seeds what the launch asks for into `container`, before the process starts.
    ///
    /// The directory repository is built here, at once, so every screen that asks the container for
    /// it gets the one over the seeded cache; the writes to the cache and the Keychain run on the
    /// returned task, which the launch does not wait for: the UI tests reach the screens that read
    /// them only after the onboarding or the login. The directory and the wrong PINs are written
    /// first, since they need no session; the session's seeds follow, after their wait for the PIN
    /// (up to `seedTimeout`), which holds up nothing. Nil when there is nothing to seed.
    @discardableResult
    func prepare(
      _ container: AppContainer, cacheDirectory: URL = OrgDirectoryCache.applicationSupportDirectory
    ) -> Task<Void, Never>? {
      if stagedShare { Self.stageShare(in: container.shareInbox) }
      guard directory != nil || pinFailures != nil || seedsSession else { return nil }
      let preferences = container.securePreferences
      var seed: (bytes: Data, cache: OrgDirectoryCache)?
      if let directory {
        let cache = Self.directoryCache(in: cacheDirectory)
        Self.installDirectoryRepository(
          Self.directoryRepository(cache: cache, preferences: preferences), in: container)
        seed = (directory, cache)
      }
      let pinFailures = pinFailures
      let launch = self
      return Task.detached {
        if let seed {
          await Self.seedDirectory(seed.bytes, into: seed.cache, clock: Self.directoryClock)
        }
        if let pinFailures {
          await Self.raisePinFailures(to: pinFailures, in: preferences)
        }
        await launch.seedSession(in: container)
      }
    }

    /// A 1x1 transparent PNG, the picture of the staged share.
    static let stagedPicture = Data(
      base64Encoded:
        "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mNkYPhfDwAChwGA60e6kgAAAABJRU5ErkJggg=="
    )

    /// Stages the share a UI test finds: one picture and `stagedShareText`, in `inbox`, as the
    /// extension would.
    static func stageShare(in inbox: ShareInbox?) {
      guard let inbox, let picture = stagedPicture else { return }
      let file = FileManager.default.temporaryDirectory.appending(
        path: "uitest-share-\(UUID().uuidString).png", directoryHint: .notDirectory)
      defer { try? FileManager.default.removeItem(at: file) }
      do {
        try picture.write(to: file)
        try inbox.stage(
          text: stagedShareText,
          files: [
            ShareInbox.Source(
              file: file, route: .media, name: "picture.png", mediaType: "image/png")
          ])
      } catch {
        NyxLog(.app).error("UI test share not staged: \(errorTypeName(error))")
      }
    }

    /// Makes `repository` the one `container.orgDirectoryRepository` hands out, unless the
    /// container has built its own already: true when it did.
    @discardableResult
    static func installDirectoryRepository(
      _ repository: OrgDirectoryRepositoryImpl, in container: AppContainer
    ) -> Bool {
      _ = container.singles.value(directoryRepositoryKey) { repository }
      let installed = container.orgDirectoryRepository === repository
      if !installed { NyxLog(.app).error("UI test directory repository not installed") }
      return installed
    }

    /// What the seeded directory is verified with, as it is seeded and as the cache reads it back:
    /// the key the shared directory fixture is signed with (`SignedDirectoryVerifier.fixture`, which
    /// a debug build has, as it has this hook), so the fixture keeps verifying once the shipped
    /// trust anchors hold the production key alone.
    static var directoryVerifier: SignedDirectoryVerifier { .fixture }

    /// The directory cache of a seeded launch, in `cacheDirectory`: read against `directoryOrigin`,
    /// verifying with `directoryVerifier`.
    static func directoryCache(
      in cacheDirectory: URL = OrgDirectoryCache.applicationSupportDirectory
    ) -> OrgDirectoryCache {
      OrgDirectoryCache(
        originConfig: MediatorOriginConfig(origin: directoryOrigin), cacheDirectory: cacheDirectory,
        verifier: directoryVerifier)
    }

    /// The way to the directory of a seeded launch: none.
    private struct NoDirectoryTransport: DirectoryTransport {
      func get<T>(
        path: String, headers: [String: String],
        read: (HTTPURLResponse, URLSession.AsyncBytes) async throws -> T
      ) async throws -> T {
        throw DirectoryTorError("A seeded launch has no way to the directory")
      }
    }

    /// The directory repository of a seeded launch: over `cache`, fetching from no origin, so a
    /// refresh the user asks for fails without dialing, reading `directoryClock`.
    static func directoryRepository(
      cache: OrgDirectoryCache, preferences: SecurePreferences
    ) -> OrgDirectoryRepositoryImpl {
      let noOrigin = MediatorOriginConfig(origin: nil)
      return OrgDirectoryRepositoryImpl(
        dataSource: OrgDirectoryDataSource(
          transport: NoDirectoryTransport(), originConfig: noOrigin, clock: directoryClock),
        cache: cache, userPreferences: preferences, clock: directoryClock)
    }

    /// Verifies `bytes` with `directoryVerifier` and stores them in `cache` as fetched at `clock`'s
    /// time: true when they verified and were handed to the cache. Expiry is not checked, as the
    /// cache does not check it as it reads the document back.
    @discardableResult
    static func seedDirectory(
      _ bytes: Data, into cache: OrgDirectoryCache, clock: any NyxClock
    ) async -> Bool {
      let document: VerifiedDirectoryDocument
      do {
        document = try directoryVerifier.verify(
          bodyBytes: bytes, mediatorOrigin: directoryOrigin, minVersion: 0, freshAt: nil)
      } catch {
        NyxLog(.app).error("UI test directory not seeded: \(error.description)")
        return false
      }
      await cache.store(document, etag: nil, fetchedAt: clock.currentTimeMillis)
      return true
    }

    /// The conversation and message a seeded launch stores: ours under `ownDid`, the peer's under
    /// `peerDid`.
    static func seedRecords(
      now: Int64
    ) -> (conversation: ConversationRecord, message: MessageRecord) {
      let ownDid = "did:peer:2.UITestSelf"
      let peerDid = "did:peer:2.UITestPeer"
      let participants =
        #"[{"userId":"\#(ownDid)","displayName":"Me","role":"OWNER","isCurrentUser":true,"joinedAt":1000},"#
        + #"{"userId":"\#(peerDid)","displayName":"\#(seedPeerName)","role":"MEMBER","isCurrentUser":false,"joinedAt":1000}]"#
      let conversation = ConversationRecord(
        id: seedConversationId, displayName: seedPeerName, participants: participants,
        timestamp: now, type: "DIRECT", status: "ACTIVE")
      let message = MessageRecord(
        id: "uitest-message-1", wireId: "uitest-message-1", conversationId: seedConversationId,
        senderId: peerDid,
        content: seedPeerMessage, timestamp: now, status: "DELIVERED", type: "TEXT")
      return (conversation, message)
    }

    /// Whether the launch seeds something into the session: the conversation of `seedChat`, or the
    /// one a staged share can go into.
    var seedsSession: Bool { seedChat || stagedShare }

    /// Stores what the launch seeds into the session (`seedChat`'s conversation and message,
    /// `stagedShare`'s share target) once the PIN has opened the session's database. This is the
    /// one path that seeds the session, so no seed waits for it in a place of its own.
    ///
    /// The session's graph is built by the PIN's opening of the database, so this looks for the
    /// graph without building it, then writes, trying again while the database is not yet open
    /// (`NyxDatabaseError.closed`). Gives up after `seedTimeout`.
    func seedSession(in container: AppContainer) async {
      guard seedsSession else { return }
      let clock = ContinuousClock()
      let deadline = clock.now.advanced(by: Self.seedTimeout)
      while clock.now < deadline {
        try? await clock.sleep(for: Self.seedPollInterval)
        guard container.isSessionOpened else { continue }
        let session = container.session()
        do {
          if seedChat {
            let records = Self.seedRecords(now: SystemClock().currentTimeMillis)
            try await session.conversationStore.insertConversation(records.conversation)
            try await session.messageStore.insertMessage(records.message)
          }
          if stagedShare { try await Self.seedShareTarget(in: session) }
          return
        } catch NyxDatabaseError.closed {
          continue
        } catch {
          NyxLog(.app).error("UI test session not seeded: \(errorTypeName(error))")
          return
        }
      }
      NyxLog(.app).error("UI test session not seeded: the session did not open")
    }

    /// Gives the signed-in session the one conversation a staged share can go into, the account
    /// being new and holding none. A second call finds it there and changes nothing.
    private static func seedShareTarget(in session: SessionContainer) async throws {
      let record = ConversationRecord(
        id: shareTargetId, displayName: shareTargetName,
        participants:
          #"[{"userId":"uitest-peer","displayName":"Share Target","role":"MEMBER","isCurrentUser":false,"joinedAt":1000}]"#,
        timestamp: SystemClock().currentTimeMillis, type: "DIRECT")
      do {
        try await session.conversationStore.insertConversation(record)
      } catch NyxDatabaseError.closed {
        throw NyxDatabaseError.closed
      } catch {
        // Already there from an earlier launch
        NyxLog(.app).debug("UI test share target not seeded: \(errorTypeName(error))")
      }
    }

    /// Raises the stored total of wrong PINs in `preferences` to `total`, keeping the rest of the
    /// record: a lower total, and a running lockout, are left as they are.
    static func raisePinFailures(to total: Int, in preferences: SecurePreferences) async {
      do {
        var record = PinAttemptRecord()
        for try await stored in preferences.getPinAttemptInfo() {
          record = stored ?? PinAttemptRecord()
          break
        }
        guard total > record.totalFailedAttempts else { return }
        record.totalFailedAttempts = total
        try preferences.setPinAttemptInfo(record)
      } catch {
        NyxLog(.app).error("UI test PIN failures not raised: \(errorTypeName(error))")
      }
    }
  }
#endif
