import Foundation
import NyxOnion
import NyxTestSupport
import NyxTor
import Testing

@testable import NyxAppCore

/// How the app carries Tor: the onion hosts come from the build, ATS allows
/// cleartext to those hosts and no other, nothing but a test starts the client, and making the
/// container touches neither the native library nor the disk.
@MainActor
struct TorWiringTests {
  /// The files of the container's own object graph, `AppContainer` and the extensions that
  /// hold its network and attachment halves, and the diagnostics report that starts Tor for its
  /// one send.
  static let containerFiles = [
    "Container/AppContainer.swift", "Container/AppContainer+Network.swift",
    "Container/AppContainer+Attachments.swift", "Container/AppContainer+Mailbox.swift",
    "Container/AppContainer+Wake.swift", "Container/MailboxLinksDialer.swift",
    "Container/SessionContainer.swift", "Container/AppContainer+Diag.swift",
    "Diagnostics/TorDiagTransport.swift",
  ]

  static func isContainer(_ path: String) -> Bool {
    containerFiles.contains { path.hasSuffix($0) }
  }

  static func container(of sources: [String: String]) -> String {
    sources.filter { isContainer($0.key) }.values.joined(separator: "\n")
  }

  /// The calls' half of the container, which is not among `containerFiles`: its one business with
  /// Tor is the warmup of an answered ring, which may run on a locked phone, where the saved bridge
  /// choice cannot be read. The warmup takes the controller, and the copy of the choice kept beside
  /// the wake keys, which throws when there is none.
  static let callsFile = "Container/AppContainer+Calls.swift"
  static let warmupBridges = "bridges: { [store = wakeTagStore] in try store.bridges() },"
  static let warmupArguments = "tor: torController, " + warmupBridges

  // MARK: The build

  @Test(
    "the onion hosts come from the build setting, and Info.plist holds no ATS exception of its own")
  func infoPlist() throws {
    let info = try AppSources.plist("App/Info.plist")
    #expect(info[OnionHosts.infoKey] as? String == "$(MEDIATOR_ONION_HOSTS)")
    #expect(OnionHosts.infoKey == "NyxMediatorOnionHosts")

    let ats = try #require(info["NSAppTransportSecurity"] as? [String: Any])
    // The exceptions are written for the hosts of the build by the build phase, and no arbitrary
    // load, local-networking or per-domain cleartext rule is allowed to creep in beside it
    #expect(Set(ats.keys) == ["NSPinnedDomains"])
  }

  @Test(
    "the project runs the onion hosts script on the app target, and it is the only script phase")
  func buildPhase() throws {
    let project = try String(
      contentsOf: AppSources.repositoryRoot.appending(path: "Nyx.xcodeproj/project.pbxproj"),
      encoding: .utf8)
    #expect(project.components(separatedBy: "isa = PBXShellScriptBuildPhase;").count == 2)
    #expect(project.contains("scripts/tor/onion_hosts.py"))
    #expect(project.contains("onion_hosts.py\\\" apply"))
    #expect(project.contains("${MEDIATOR_ONION_HOSTS:-}"))
  }

  @Test("no build setting, source or plist allows arbitrary loads")
  func noArbitraryLoads() throws {
    let root = AppSources.repositoryRoot
    for path in ["App/Info.plist", "NotificationService/Info.plist", "ShareExtension/Info.plist"] {
      let url = root.appending(path: path)
      guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else {
        continue
      }
      let text = try String(contentsOf: url, encoding: .utf8)
      #expect(!text.contains("NSAllowsArbitraryLoads"), "\(path)")
      #expect(!text.contains("NSAllowsLocalNetworking"), "\(path)")
    }
  }

  // MARK: Who starts Tor

  @Test(
    "only the container makes the controller and the device wipe wipes it: nothing else starts, wipes or sleeps it"
  )
  func nothingStartsTor() throws {
    let sources = try AppSources.read()
    for (path, text) in sources
    where !Self.isContainer(path) && !path.hasSuffix("AppContainer+Backup.swift") {
      // The warmup's import and arguments are the calls' exception, and nothing else in that file
      let source =
        path.hasSuffix(Self.callsFile)
        ? text.replacing("import NyxTor\n", with: "").replacing(Self.warmupArguments, with: "")
        : text
      #expect(!source.contains("TorController"), "\(path)")
      #expect(!source.contains("torController"), "\(path)")
      // The Licences screen imports NyxTor only for TorLicenses.files, the go-pt licence texts.
      #expect(
        !source.contains("import NyxTor") || path.hasSuffix("Main/AppLicences.swift"), "\(path)")
    }
    let calls = try #require(sources.first { $0.key.hasSuffix(Self.callsFile) }?.value)
    #expect(calls.components(separatedBy: Self.warmupArguments).count == 2)
    // One place asks the warmup for Tor: the call that wants a route
    #expect(calls.components(separatedBy: "armup.want(").count == 2)
    // The device wipe reaches the controller for one call, which clears Tor's files and holds
    let backup = try #require(
      sources.first { $0.key.hasSuffix("Container/AppContainer+Backup.swift") }?.value)
    #expect(backup.components(separatedBy: "torController").count == 2)
    #expect(backup.contains("torController.wipe()"))
    #expect(!backup.contains("import NyxTor"))
    let container = Self.container(of: sources)
    #expect(container.contains("TorController.live("))
    #expect(!container.contains("torController.start"))
    #expect(!container.contains(".start(bridges"))
  }

  @Test(
    "only the container names the whistle links' module: the rest reaches them by NyxDomain's ports"
  )
  func onlyTheContainerImportsTheLinks() throws {
    let sources = try AppSources.read()
    for (path, source) in sources where !Self.isContainer(path) {
      #expect(!source.contains("import NyxWhistle"), "\(path)")
      #expect(!source.contains("WhistleLinks("), "\(path)")
    }
  }

  @Test("every start of Tor takes its bridge choice from the container's saved one")
  func startersTakeTheContainersChoice() throws {
    let bridgeArgument = /bridges:\s*([^\s,)]+)/
    for (path, text) in try AppSources.read() {
      // The ring's warmup reads the copy a locked phone can read (`warmupBridges`)
      let source =
        path.hasSuffix(Self.callsFile) ? text.replacing(Self.warmupBridges, with: "") : text
      for match in source.matches(of: bridgeArgument) where !match.1.hasPrefix("@") {
        // The wake follower reads the saved choice directly: it is no async closure
        let choices: Set<Substring> = [
          "torBridges", "torBridgeStore.current", "app.torBridgeStore.current",
        ]
        #expect(choices.contains(match.1), "\(path): \(match.0)")
      }
    }
    let container = Self.container(of: try AppSources.read())
    #expect(container.contains("bridges: torBridges,"))
    // An unreadable choice throws out of the start; it never reads as "no bridge"
    #expect(container.contains("return { try store.current() }"))
    #expect(!container.contains("try? store.current()"))
  }

  // MARK: The container

  @Test("making the controller starts nothing, makes no file and leaves the status off")
  func containerMakesNothing() throws {
    let harness = try ContainerHarness()
    let controller = harness.container.torController

    #expect(controller.status == .off)
    #expect(harness.container.torController === controller)
    let tor = harness.directory.appending(path: "tor")
    #expect(!FileManager.default.fileExists(atPath: tor.path(percentEncoded: false)))
  }

  @Test("a build with no onion host cannot start the client")
  func noHostNoClient() async throws {
    let harness = try ContainerHarness()

    let status = try await harness.container.torController.start()

    #expect(status == .failed(code: "no_onion_hosts"))
    #expect(
      !FileManager.default.fileExists(
        atPath: harness.directory.appending(path: "tor").path(percentEncoded: false)))
  }
}
