import Foundation
import NyxData
import NyxDomain
import NyxFixtures
import NyxFoundation
import NyxNetwork
import NyxPersistence
import NyxProtocol
import NyxPushCore
import NyxSecurity
import NyxTestSupport
import Testing
import os

@testable import NyxAppCore

#if DEBUG
  /// The UI tests' launch hook, `UITestLaunch`: what it reads from a launch, and what it empties and
  /// seeds. A launch without its arguments asks nothing of it, so the shipping app never runs it.
  ///
  /// No test here runs the hook over the test process's own container: the storage it empties is
  /// handed in.
  @Suite(.timeLimit(.minutes(1)))
  struct UITestLaunchTests {
    private let folder = TemporaryFolder("UITestLaunchTests")

    // MARK: - Debug builds only

    static let hookSource = "Packages/NyxKit/Sources/NyxAppCore/Container/UITestLaunch.swift"
    static let appDelegate = "Packages/NyxKit/Sources/NyxAppCore/AppDelegate.swift"

    @Test("should be compiled into debug builds only, so a release build reads no launch argument")
    func compiledIntoDebugOnly() throws {
      // The hook's whole file, its imports aside, is one `#if DEBUG` block
      let hook = try #require(try SourceScan.code(of: Self.hookSource))
      let lines = hook.split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
        .filter { !$0.isEmpty && !$0.hasPrefix("import ") }
      #expect(lines.first == "#if DEBUG")
      #expect(lines.last == "#endif")
      let topLevel = hook.split(separator: "\n").filter { $0.hasPrefix("#") }
      #expect(topLevel == ["#if DEBUG", "#endif"])

      // The app delegate, which makes the app over it and seeds the session through the hook, is
      // the only other source that names it, and only inside `#if DEBUG`
      let naming = try SourceScan.files(matching: /\bUITestLaunch\b/)
      #expect(Set(naming) == [Self.hookSource, Self.appDelegate])
      let code = try #require(try SourceScan.code(of: Self.appDelegate))
      #expect(Self.namesOutsideDebug(code, /\bUITestLaunch\b/) == [], "\(Self.appDelegate)")
      #expect(SourceScan.names(code, /\bUITestLaunch\b/), "\(Self.appDelegate)")
    }

    @Test("should find a name outside a debug block, and none inside one")
    func findsANameOutsideDebug() {
      let code = """
        #if DEBUG
          let a = UITestLaunch.current
        #else
          let b = UITestLaunch.current
        #endif
        let c = UITestLaunch.current
        #if os(iOS)
          let d = UITestLaunch.current
        #endif
        """

      #expect(Self.namesOutsideDebug(code, /\bUITestLaunch\b/) == [4, 6, 8])
    }

    /// The lines, from 1, of `code` that match `pattern` outside the `#if DEBUG` branch of a
    /// conditional block.
    static func namesOutsideDebug(_ code: String, _ pattern: Regex<Substring>) -> [Int] {
      // `SourceScan`'s word boundary: Unicode's runs `UITestLaunch.current` into one word
      let simple = pattern.wordBoundaryKind(.simple)
      var branches: [Bool] = []
      var found: [Int] = []
      for (index, line) in code.split(separator: "\n", omittingEmptySubsequences: false)
        .enumerated()
      {
        let trimmed = line.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("#if ") {
          branches.append(trimmed == "#if DEBUG")
        } else if trimmed.hasPrefix("#else") || trimmed.hasPrefix("#elseif") {
          if !branches.isEmpty { branches[branches.count - 1] = false }
        } else if trimmed.hasPrefix("#endif") {
          _ = branches.popLast()
        } else if line.contains(simple), !branches.contains(true) {
          found.append(index + 1)
        }
      }
      return found
    }

    // MARK: - Reading the launch

    @Test("should ask nothing of a launch without its arguments")
    func asksNothingByDefault() {
      let launch = UITestLaunch(
        arguments: ["/Nyx.app/Nyx", "-AppleLanguages", "(en)"], environment: ["HOME": "/"])

      #expect(launch == nil)
    }

    @Test("should read the UI test argument alone as a launch that asks for nothing else")
    func readsTheUITestArgumentAlone() {
      let launch = UITestLaunch(
        arguments: ["Nyx", "-AppleLanguages", "(en)", "-NyxUITest"], environment: [:])

      #expect(launch == UITestLaunch())
    }

    @Test("should read a fresh start, a total of wrong PINs and a directory")
    func readsEveryRequest() {
      let directory = Data("{\"version\":7}".utf8)

      let launch = UITestLaunch(
        arguments: ["Nyx", "-NyxUITestFreshStart", "-NyxUITestPinFailures", "15"],
        environment: ["NYX_UITEST_DIRECTORY": directory.base64EncodedString()])

      #expect(launch == UITestLaunch(freshStart: true, pinFailures: 15, directory: directory))
    }

    @Test("should read the seeded chat on its own, or with the other requests")
    func readsTheSeedChat() {
      #expect(
        UITestLaunch(arguments: ["Nyx", UITestLaunch.seedChatArgument], environment: [:])
          == UITestLaunch(seedChat: true))
      #expect(
        UITestLaunch(
          arguments: ["Nyx", "-NyxUITest", UITestLaunch.freshStartArgument],
          environment: [:]) == UITestLaunch(freshStart: true))
    }

    @Test("should take a total of wrong PINs up to its maximum", arguments: ["1", "1000"])
    func takesATotalInRange(total: String) {
      let launch = UITestLaunch(
        arguments: ["Nyx", UITestLaunch.pinFailuresArgument, total], environment: [:])

      #expect(launch == UITestLaunch(pinFailures: Int(total)))
    }

    @Test(
      "should leave out a total of wrong PINs that is not a whole number from 1 to the maximum",
      arguments: ["0", "-3", "1001", "ten", "1.5", ""])
    func leavesOutABadTotal(total: String) {
      let alone = UITestLaunch(
        arguments: ["Nyx", UITestLaunch.pinFailuresArgument, total], environment: [:])
      let withFreshStart = UITestLaunch(
        arguments: [
          "Nyx", UITestLaunch.freshStartArgument, UITestLaunch.pinFailuresArgument, total,
        ],
        environment: [:])

      #expect(alone == nil)
      #expect(withFreshStart == UITestLaunch(freshStart: true))
    }

    @Test("should leave out a total of wrong PINs that is missing")
    func leavesOutAMissingTotal() {
      #expect(
        UITestLaunch(arguments: ["Nyx", UITestLaunch.pinFailuresArgument], environment: [:]) == nil)
    }

    @Test("should leave out a directory that is not base64")
    func leavesOutABadDirectory() {
      let launch = UITestLaunch(
        arguments: ["Nyx"], environment: [UITestLaunch.directoryEnvironmentKey: "not base64!"])

      #expect(launch == nil)
    }

    @Test("should read the arguments and the environment variable the UI tests send")
    func matchesTheUITests() throws {
      #expect(UITestLaunch.uiTestArgument == "-NyxUITest")
      #expect(UITestLaunch.freshStartArgument == "-NyxUITestFreshStart")
      #expect(UITestLaunch.pinFailuresArgument == "-NyxUITestPinFailures")
      #expect(UITestLaunch.seedChatArgument == "-NyxUITestSeedChat")
      #expect(UITestLaunch.directoryEnvironmentKey == "NYX_UITEST_DIRECTORY")

      // NyxUITests cannot import the hook, so its `LaunchHook` writes the same values out
      let source = try String(
        contentsOf: AppSources.repositoryRoot.appending(
          path: "NyxUITests/Support/AppUnderTest.swift"),
        encoding: .utf8)
      #expect(source.contains("uiTestArgument = \"\(UITestLaunch.uiTestArgument)\""))
      #expect(source.contains("freshStartArgument = \"\(UITestLaunch.freshStartArgument)\""))
      #expect(source.contains("pinFailuresArgument = \"\(UITestLaunch.pinFailuresArgument)\""))
      #expect(source.contains("seedChatArgument = \"\(UITestLaunch.seedChatArgument)\""))
      #expect(
        source.contains("directoryEnvironmentKey = \"\(UITestLaunch.directoryEnvironmentKey)\""))
    }

    // MARK: - The platform

    @Test("should run a UI test launch with no mediator, whatever mediator the build names")
    @MainActor
    func runsWithNoMediator() throws {
      let endpoint = try #require(
        MediatorEndpoint(
          webSocketURL: "wss://mediator.example.org/ws", mediatorDID: "did:peer:2.Ez6LSmediator"))
      var built = try ContainerHarness().platform
      built.endpoint = endpoint

      let uiTest = UITestLaunch.platform(built, for: UITestLaunch())
      let other = UITestLaunch.platform(built, for: nil)

      #expect(uiTest.endpoint == nil)
      #expect(uiTest.keychainAccessGroup == built.keychainAccessGroup)
      #expect(uiTest.applicationSupportDirectory == built.applicationSupportDirectory)
      #expect(other.endpoint == endpoint)
    }

    // MARK: - A fresh start

    @Test("should empty the directories, the push state and the language, and keep the directories")
    func emptiesStorage() throws {
      let files = FileManager.default
      let support = folder.url.appending(path: "Application Support", directoryHint: .isDirectory)
      let caches = folder.url.appending(path: "Caches", directoryHint: .isDirectory)
      let missing = folder.url.appending(path: "Missing", directoryHint: .isDirectory)
      let directoryCache = support.appending(path: "directory", directoryHint: .isDirectory)
      try files.createDirectory(at: directoryCache, withIntermediateDirectories: true)
      try files.createDirectory(at: caches, withIntermediateDirectories: true)
      try Data("{}".utf8).write(to: directoryCache.appending(path: "directory.json"))
      try Data().write(to: support.appending(path: "com.nyx.nyxchat.keychain-install"))
      try Data("cached".utf8).write(to: caches.appending(path: "image"))
      let pushState = PushStateStore(baseDirectory: folder.url.appending(path: "group"))
      _ = try pushState.update { state in
        var registered = state
        registered.token = "token"
        return registered
      }
      var languageCleared = false
      var storageSettingsCleared = false

      UITestLaunch.emptyStorage(
        directories: [support, caches, missing], pushState: pushState,
        clearLanguage: { languageCleared = true },
        clearStorageSettings: { storageSettingsCleared = true })

      #expect(try files.contentsOfDirectory(atPath: support.path(percentEncoded: false)).isEmpty)
      #expect(try files.contentsOfDirectory(atPath: caches.path(percentEncoded: false)).isEmpty)
      #expect(!files.fileExists(atPath: missing.path(percentEncoded: false)))
      #expect(pushState.read() == PushState())
      #expect(languageCleared)
      #expect(storageSettingsCleared, "the reminder's interval does not outlive a fresh start")
    }

    // MARK: - The seeded chat

    @Test("should seed a direct chat whose peer's message is the peer's, not ours")
    func seededRecordsAreAPeersMessage() throws {
      let records = UITestLaunch.seedRecords(now: 5_000)

      let conversation = ConversationMapper.toDomainModel(records.conversation)
      let own = try #require(conversation.participants.first { $0.isCurrentUser })
      let peer = try #require(conversation.participants.first { !$0.isCurrentUser })
      #expect(conversation.type == .direct)
      #expect(conversation.status == .active)
      #expect(peer.displayName == UITestLaunch.seedPeerName)
      #expect(records.message.conversationId == records.conversation.id)
      #expect(records.message.senderId == peer.userId)
      #expect(records.message.senderId != own.userId)
      #expect(records.message.content == UITestLaunch.seedPeerMessage)
    }

    @Test(
      "should store the seeded chat once the PIN has opened the session, and not build it before")
    @MainActor
    func seedsAfterThePin() async throws {
      let harness = try ContainerHarness()
      try harness.makeDatabase()
      let container = harness.container
      container.authenticationStateManager.setSetupCompletedState(true)
      container.keyGate.load(.testKeys())

      let seeding = Task {
        await UITestLaunch(seedChat: true, stagedShare: true).seedSession(in: container)
      }
      try await Task.sleep(for: UITestLaunch.seedPollInterval * 5)
      #expect(!container.isSessionOpened, "the seed builds no session of its own")

      try await container.authenticationStateManager.onLoginSuccess()
      await seeding.value

      let session = container.session()
      let conversation = try await session.conversationStore.getConversationById(
        UITestLaunch.seedConversationId)
      let message = try await session.messageStore.getMessageById("uitest-message-1")
      #expect(conversation?.displayName == UITestLaunch.seedPeerName)
      #expect(message?.content == UITestLaunch.seedPeerMessage)
      // The share target comes by the same path, after the same wait
      let target = try await session.conversationStore.getConversationById(
        UITestLaunch.shareTargetId)
      #expect(target?.displayName == UITestLaunch.shareTargetName)
    }

    /// The wrong PINs go to the container's Keychain, which a test host has no access to, so only
    /// the directory is watched: it is written first and the wrong PINs second, both ahead of the
    /// session's wait in the one task.
    @Test("should seed the directory while the session's seed still waits for the PIN")
    @MainActor
    func directoryDoesNotWaitForTheSession() async throws {
      let harness = try ContainerHarness()
      try harness.makeDatabase()
      let container = harness.container
      container.authenticationStateManager.setSetupCompletedState(true)
      container.keyGate.load(.testKeys())
      let launch = UITestLaunch(directory: try fixtureBytes(), seedChat: true)
      let preferences = container.securePreferences
      let cacheDirectory = folder.url.appending(path: "prepared", directoryHint: .isDirectory)
      let seeding = try #require(launch.prepare(container, cacheDirectory: cacheDirectory))

      // The directory is in the cache with the session still closed, so it did not wait for it:
      // inside the 15 minutes from the seed a refresh serves the cache, and a repository over it
      // has no origin to fetch from
      let stored = OSAllocatedUnfairLock(initialState: false)
      let watcher = Task {
        while !Task.isCancelled {
          let reader = UITestLaunch.directoryRepository(
            cache: UITestLaunch.directoryCache(in: cacheDirectory), preferences: preferences)
          if case .success = await reader.refresh(force: false) { stored.withLock { $0 = true } }
          try? await Task.sleep(for: .milliseconds(5))
        }
      }
      let landed = await waitUntil { stored.withLock { $0 } }
      watcher.cancel()
      #expect(landed, "the directory was not stored while the session was closed")
      #expect(!container.isSessionOpened)

      // The wait for the session ends with its seeds
      try await container.authenticationStateManager.onLoginSuccess()
      await seeding.value
      let conversation = try await container.session().conversationStore.getConversationById(
        UITestLaunch.seedConversationId)
      #expect(conversation?.displayName == UITestLaunch.seedPeerName)
    }

    // MARK: - The directory

    @Test("should make the seeded repository the container's, unless the container built its own")
    @MainActor
    func installsTheRepository() throws {
      let harness = try ContainerHarness()
      let preferences = harness.container.securePreferences
      let seeded = UITestLaunch.directoryRepository(cache: cache(), preferences: preferences)
      let later = UITestLaunch.directoryRepository(cache: cache(), preferences: preferences)

      #expect(UITestLaunch.installDirectoryRepository(seeded, in: harness.container))
      #expect(!UITestLaunch.installDirectoryRepository(later, in: harness.container))
      #expect(harness.container.orgDirectoryRepository === seeded)
    }

    /// In a debug build, which the tests run, the hook verifies with the key the fixture is signed
    /// with (`SignedDirectoryVerifier.fixture`), as it seeds and as the cache reads back.
    @Test("should store a directory that verifies, for the repository to serve without a fetch")
    func seedsAVerifiedDirectory() async throws {
      let cache = cache()
      let repository = UITestLaunch.directoryRepository(cache: cache, preferences: preferences())

      let seeded = await UITestLaunch.seedDirectory(
        try fixtureBytes(), into: cache, clock: UITestLaunch.directoryClock)

      #expect(seeded)
      // Inside the 15 minutes from the seed, a refresh serves the cache: the repository has no
      // origin, so a fetch would fail, and it reads a clock inside the fixture's validity, past
      // which the cached document would not be an answer
      guard case .success(let directory) = await repository.refresh(force: false) else {
        Issue.record("The seeded directory was not served")
        return
      }
      #expect(directory.orgs.map(\.id) == ["org_demo_news", "org_zero"])
    }

    @Test("should store the directory as fetched at the clock's time")
    func seedsAtTheClocksTime() async throws {
      let cache = cache()
      let repository = UITestLaunch.directoryRepository(cache: cache, preferences: preferences())
      let longAgo = ManualClock(wall: UITestLaunch.directoryClock.wallNow - 16 * 60)

      #expect(await UITestLaunch.seedDirectory(try fixtureBytes(), into: cache, clock: longAgo))

      // Past the 15 minutes, a refresh fetches, from no origin
      guard case .error = await repository.refresh(force: false) else {
        Issue.record("A directory fetched 16 minutes ago was served without a fetch")
        return
      }
    }

    @Test("should store nothing of a directory that does not verify")
    func refusesATamperedDirectory() async throws {
      let cacheDirectory = folder.url.appending(path: "directory", directoryHint: .isDirectory)
      let tampered = try DirectoryFixture.directoryBody(mutatingFirstOrg: {
        $0.put("name", "Tampered")
      })

      let seeded = await UITestLaunch.seedDirectory(
        Data(tampered.utf8), into: cache(cacheDirectory), clock: SystemClock())

      #expect(!seeded)
      #expect(folder.files(under: cacheDirectory).isEmpty)
    }

    // MARK: - Wrong PINs

    @Test("should raise the total of wrong PINs and keep the rest of the record")
    func raisesTheTotal() async throws {
      let preferences = preferences()
      let stored = PinAttemptRecord(
        failedAttempts: 2, totalFailedAttempts: 7, lockoutEndElapsedMs: 9_000,
        lockoutDurationMs: 60_000, bootId: "boot-1")
      try preferences.setPinAttemptInfo(stored)

      await UITestLaunch.raisePinFailures(to: 15, in: preferences)

      var raised = stored
      raised.totalFailedAttempts = 15
      #expect(try await record(in: preferences) == raised)
    }

    @Test("should raise the total of wrong PINs from no record")
    func raisesFromNothing() async throws {
      let preferences = preferences()

      await UITestLaunch.raisePinFailures(to: 10, in: preferences)

      #expect(try await record(in: preferences) == PinAttemptRecord(totalFailedAttempts: 10))
    }

    @Test("should never lower the total of wrong PINs", arguments: [5, 12])
    func neverLowersTheTotal(total: Int) async throws {
      let preferences = preferences()
      let stored = PinAttemptRecord(failedAttempts: 1, totalFailedAttempts: 12)
      try preferences.setPinAttemptInfo(stored)

      await UITestLaunch.raisePinFailures(to: total, in: preferences)

      #expect(try await record(in: preferences) == stored)
    }

    // MARK: - Helpers

    /// The hook's directory cache, over the test's folder.
    private func cache(_ directory: URL? = nil) -> OrgDirectoryCache {
      UITestLaunch.directoryCache(
        in: directory ?? folder.url.appending(path: UUID().uuidString, directoryHint: .isDirectory))
    }

    /// The fixture's signed directory, as the UI tests hand it to the hook.
    private func fixtureBytes() throws -> Data {
      Data(try DirectoryFixture.directoryBody().utf8)
    }

    /// Preferences over a Keychain of their own.
    private func preferences() -> SecurePreferences {
      SecurePreferences(keychain: MemoryKeychain())
    }

    /// The PIN attempt record `preferences` holds.
    private func record(in preferences: SecurePreferences) async throws -> PinAttemptRecord? {
      for try await record in preferences.getPinAttemptInfo() {
        return record
      }
      return nil
    }
  }
#endif
