import Foundation
import NyxDomain
import Testing

@testable import NyxAppCore

/// nyx-android's `IncomingNotifierCallersTest`: only the inbound handlers reach `IncomingNotifier`,
/// so only something another device sent and this one stored can post "New message" or "New
/// connection" (`docs/protocols/push.md`, "What a woken app does"). The send paths name it
/// nowhere, which keeps our own sends from notifying. A new caller has to join `allowed` on
/// purpose, with a test of its own. The composition root hands the notifier to the handlers by
/// their `init`, and so names its implementation only.
struct IncomingNotifierCallersTests {
  static var port: Regex<Substring> { /\bIncomingNotifier\b/ }

  static let allowed: Set<String> = [
    "Packages/NyxLogic/Sources/NyxDomain/Port/IncomingNotifier.swift",
    "Packages/NyxKit/Sources/NyxPush/Notifications/SystemIncomingNotifier.swift",
    "Packages/NyxLogic/Sources/NyxDomain/Attachment/IncomingAttachmentMessageHandler.swift",
    "Packages/NyxLogic/Sources/NyxDomain/Control/IncomingControlFrameHandler.swift",
    "Packages/NyxLogic/Sources/NyxDomain/Chat/IncomingChatMessageHandler.swift",
    "Packages/NyxLogic/Sources/NyxDomain/Invite/IncomingInvitationHandler.swift",
    "Packages/NyxLogic/Sources/NyxDomain/Whistle/IncomingWhistleMessageHandler.swift",
  ]

  @Test("only the inbound handlers name the notifier")
  func onlyInboundHandlers() throws {
    let naming = try SourceScan.files(matching: Self.port)
    #expect(naming.subtracting(Self.allowed) == [])
  }

  @Test("every file on the allowlist still names the notifier")
  func allowlistStillNames() throws {
    let naming = try SourceScan.files(matching: Self.port)
    #expect(Self.allowed.subtracting(naming) == [])
  }
}

/// nyx-android's `WakeNotifierCallersTest`: only a wake posts what a wake announces
/// (`docs/protocols/push.md`, "What a woken app does"). On iOS the notification service extension
/// shows a wake's alert itself (`WakeDelivery`), so nothing in the app posts one through
/// `WakeNotifier`; the push registrar only asks it whether a message wake can show. A new poster or
/// reader has to join the lists on purpose, with a test of its own.
struct WakeNotifierCallersTests {
  static var port: Regex<Substring> { /\bWakeNotifier\b/ }
  /// The post itself, so a function reference counts too.
  static var post: Regex<Substring> { /\bnotifyWake\b/ }

  static let posters: Set<String> = [
    "Packages/NyxLogic/Sources/NyxDomain/Port/IncomingNotifier.swift",
    "Packages/NyxKit/Sources/NyxPush/Notifications/SystemIncomingNotifier.swift",
    "Packages/NyxKit/Sources/NyxWake/WakeHits.swift",
  ]

  static let readers: Set<String> = [
    "Packages/NyxKit/Sources/NyxPush/Registration/PushRegistrar.swift"
  ]

  @Test("nothing but the port and its implementation posts a wake")
  func onlyThePortPosts() throws {
    let posting = try SourceScan.files(matching: Self.post)
    #expect(posting.subtracting(Self.posters) == [])
  }

  @Test("only the registrar names the port, beside the port and its implementation")
  func onlyTheRegistrarReads() throws {
    let naming = try SourceScan.files(matching: Self.port)
    #expect(naming.subtracting(Self.posters.union(Self.readers)) == [])
  }

  @Test("every file on the lists still names the port")
  func listsStillName() throws {
    let naming = try SourceScan.files(matching: Self.port)
    #expect(Self.posters.union(Self.readers).subtracting(naming) == [])
  }
}

/// nyx-android's `NoFirebaseBeforePinTest`: before the PIN the app asks APNs for no token. Only
/// the push registrar reaches the token client: the token path (the client, `PushTokens`, the
/// registrar and the use cases over it) is named in the files of `tokenPathFiles` and nowhere
/// else, so a new caller has to join that list on purpose, with a test of its own that it runs
/// only after a PIN. Outside the push modules, `AuthenticationStateManager` runs the
/// registration's removal at logout, `WebSocketInitializer` the registrar on an authenticated
/// connection, and the composition root builds them. A change of the privacy level reaches the
/// registrar through the use case that sets it, and the socket's initializer through
/// `PushResumedSignal`.
///
/// The cases of Firebase itself (the one class that calls it, FCM's service, its process start
/// and its files) have no counterpart: APNs needs no SDK, and the system fetches no token until
/// the app registers (parity.md, Push).
@MainActor
struct NoFirebaseBeforePinTests {
  static var tokenPath: Regex<Substring> {
    /\b(?:APNsTokenClient|PushTokenClient|PushTokens|PushRegistrar|SyncPushRegistrationUseCase|RemovePushRegistrationUseCase|registerForRemoteNotifications)\b/
  }

  static let tokenPathFiles: Set<String> = [
    "Packages/NyxKit/Sources/NyxPush/Registration/PushTokenClient.swift",
    "Packages/NyxKit/Sources/NyxPush/Registration/PushTokens.swift",
    "Packages/NyxKit/Sources/NyxPush/Registration/PushRegistrar.swift",
    "Packages/NyxLogic/Sources/NyxDomain/Push/SyncPushRegistrationUseCase.swift",
    "Packages/NyxLogic/Sources/NyxDomain/Push/RemovePushRegistrationUseCase.swift",
    "Packages/NyxLogic/Sources/NyxDomain/Auth/AuthenticationStateManager.swift",
    "Packages/NyxLogic/Sources/NyxDomain/WebSocket/WebSocketInitializer.swift",
    "Packages/NyxKit/Sources/NyxAppCore/Container/AppContainer.swift",
    "Packages/NyxKit/Sources/NyxAppCore/Container/AppContainer+Network.swift",
  ]

  @Test("only the files of the push token path name it")
  func onlyTheTokenPath() throws {
    let naming = try SourceScan.files(matching: Self.tokenPath)
    #expect(naming.subtracting(Self.tokenPathFiles) == [])
  }

  @Test("every file on the push token path allowlist still names it")
  func allowlistStillNames() throws {
    let naming = try SourceScan.files(matching: Self.tokenPath)
    #expect(Self.tokenPathFiles.subtracting(naming) == [])
  }

  @Test(
    "the push token path scan counts references and calls while look-alikes and comments do not")
  func scanReadsCode() {
    let code = """
      let client: APNsTokenClient
      tokens.registrar = PushRegistrar(store: store)
      application.registerForRemoteNotifications()
      """
    let lookAlikes = """
      // PushRegistrar is built by the container.
      /* APNsTokenClient */
      let pushRegistrarCount = 0
      let myPushTokensView = 1
      """
    #expect(SourceScan.names(code, Self.tokenPath))
    #expect(!SourceScan.names(lookAlikes, Self.tokenPath))
  }

  @Test("a launch without a PIN never asks APNs for a token")
  func launchAsksForNoToken() async throws {
    // Given - a returning user's process start and login screen
    let harness = try ContainerHarness()
    let container = harness.container
    container.authenticationStateManager.setSetupCompletedState(true)
    container.appLockObserver.start(lifecycle: container.platform.appLockLifecycle)
    container.webSocketInitializer.start()
    let shell = AppShell(container: container)
    shell.start()

    // When - the app comes and goes
    harness.lifecycle.background()
    harness.lifecycle.foreground()
    for _ in 0..<200 { await Task.yield() }

    // Then - nothing registered for remote notifications, so APNs was asked for no token
    #expect(harness.remoteNotifications.registerCalls == 0)
    #expect(container.platform.pushStateStore.read().token == nil)
  }
}

/// The app's Swift sources, the modules', the extension's and the app target's, read once with
/// their comments blanked. A `\b` in a pattern is a boundary between a word character and another,
/// as in Kotlin's regexes, not Unicode's word boundary, which runs `KeyGate.Site` into one word.
enum SourceScan {
  static let directories = [
    "App", "NotificationService", "Packages/NyxKit/Sources", "Packages/NyxLogic/Sources",
    "Packages/NyxCore/Sources",
  ]

  /// The code of each source by its path relative to the repository, or what reading them threw.
  private static let blanked = Result { try read() }

  /// The paths, relative to the repository, of the sources whose code matches `pattern`.
  static func files(matching pattern: Regex<Substring>) throws -> Set<String> {
    let pattern = pattern.wordBoundaryKind(.simple)
    return Set(try blanked.get().filter { $0.value.contains(pattern) }.keys)
  }

  /// The code of the source at `path`, relative to the repository, or nil when there is none.
  static func code(of path: String) throws -> String? {
    try blanked.get()[path]
  }

  /// Whether the code of `source`, its comments blanked, matches `pattern`.
  static func names(_ source: String, _ pattern: Regex<Substring>) -> Bool {
    blankComments(source).contains(pattern.wordBoundaryKind(.simple))
  }

  /// The paths, relative to the repository, of every source the scan reads.
  static func paths() throws -> Set<String> {
    Set(try blanked.get().keys)
  }

  /// Each match of `pattern` in the code of `source`, its comments blanked: the line it is on,
  /// counted from 1, and the text it matched, in the order they come.
  static func references(in source: String, _ pattern: Regex<Substring>) -> [Reference] {
    let code = blankComments(source)
    return code.matches(of: pattern.wordBoundaryKind(.simple)).map { match in
      Reference(
        line: code[..<match.range.lowerBound].count { $0 == "\n" } + 1,
        name: String(match.output))
    }
  }

  /// Each match of `pattern` in every source, as `path:line: name`.
  static func references(matching pattern: Regex<Substring>) throws -> [String] {
    try blanked.get().sorted { $0.key < $1.key }.flatMap { path, code in
      references(in: code, pattern).map { "\(path):\($0.line): \($0.name)" }
    }
  }

  /// A match of a scan: its line, from 1, and the text it matched.
  struct Reference: Equatable {
    var line: Int
    var name: String
  }

  private static func read() throws -> [String: String] {
    var sources: [String: String] = [:]
    for directory in directories {
      let root = AppSources.repositoryRoot.appending(path: directory, directoryHint: .isDirectory)
      guard let files = FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil)
      else { throw CocoaError(.fileReadNoSuchFile) }
      for case let url as URL in files where url.pathExtension == "swift" {
        let relative = url.path(percentEncoded: false)
          .replacingOccurrences(of: root.path(percentEncoded: false), with: "")
        sources[directory + "/" + relative] = blankComments(
          try String(contentsOf: url, encoding: .utf8))
      }
    }
    return sources
  }
}
