import Foundation
import NyxAttachments
import NyxData
import NyxProtocol
import NyxWake
import Testing

@testable import NyxAppCore

/// The app's `Info.plist` against what the modules schedule: `BGTaskScheduler` runs only the
/// tasks the app lists, and a request for one it does not list throws.
struct AppBundleTests {
  @Test(
    "the app permits each background task of the transfers, the auto-delete and the wake-log check, and no other"
  )
  func backgroundTaskIdentifiers() throws {
    let info = try AppSources.plist("App/Info.plist")
    let permitted = try #require(info["BGTaskSchedulerPermittedIdentifiers"] as? [String])
    #expect(
      Set(permitted) == [
        PlatformTransferScheduler.queuedTaskIdentifier,
        PlatformTransferScheduler.uploadRetryTaskIdentifier,
        PlatformTransferScheduler.downloadRetryTaskIdentifier,
        PlatformTransferScheduler.uploadTaskPattern,
        PlatformTransferScheduler.downloadTaskPattern,
        BackgroundStorageWorkScheduler.autoDeleteTaskIdentifier,
        SystemPresenceScheduler.wakeTaskIdentifier,
        WakeRefreshScheduler.taskIdentifier,
      ])
    #expect(permitted.count == Set(permitted).count)
  }

  @Test("the app runs processing, fetch and call background modes, and no silent push wakes it")
  func backgroundModes() throws {
    let info = try AppSources.plist("App/Info.plist")
    let modes = try #require(info["UIBackgroundModes"] as? [String])
    // A wake is an alert push the notification service extension rewrites, and no
    // `didReceiveRemoteNotification` handler reads a silent one, so `remote-notification` is not
    // a mode (iOS audit IA14). `voip` and `audio` are the calls' PushKit ring and call audio.
    #expect(!modes.contains("remote-notification"))
    #expect(Set(modes) == ["processing", "fetch", "voip", "audio"])
  }

  /// The port of `MergedManifestTest`'s `only the invite link entry point takes a VIEW link,
  /// verified, on one exact host and path`: an `https` link of one host is the app's to open, and
  /// the app takes no other kind of link.
  @Test("the app opens an https link of the invite host only, and has no URL scheme of its own")
  func inviteLinkDomain() throws {
    let entitlements = try AppSources.plist("App/Nyx.entitlements")
    let domains = try #require(
      entitlements["com.apple.developer.associated-domains"] as? [String])
    // One domain, the host the codec encodes and decodes, and no wildcard or `?mode=developer`
    #expect(domains == ["applinks:\(InviteLinkCodec.inviteHost)"])

    let info = try AppSources.plist("App/Info.plist")
    #expect(info["CFBundleURLTypes"] == nil)
  }

  @Test("the app reads its team prefix, its shared Keychain group and its mediator from the build")
  func buildSettings() throws {
    let info = try AppSources.plist("App/Info.plist")
    #expect(info["NyxAppIdentifierPrefix"] as? String == "$(AppIdentifierPrefix)")
    #expect(
      info["NyxSharedKeychainAccessGroup"] as? String
        == "$(AppIdentifierPrefix)com.nyx.nyxchat.shared")
    #expect(info["NyxMediatorWebSocketURL"] as? String == "$(BASE_URL_WEBSOCKET)")
    #expect(info["NyxMediatorDID"] as? String == "$(FIXED_MEDIATOR_DID)")
    #expect(info["NyxPayIssuerURL"] as? String == "$(PAY_ISSUER_URL)")
    #expect(info["NyxPayCodeEntry"] as? String == "$(PAY_CODE_ENTRY)")
  }

  @Test("the mediator's build settings come from Config/Mediator.xcconfig, which is not committed")
  func mediatorSettings() throws {
    // The project's Debug and Release take Config/Base.xcconfig as their base configuration
    let project = try text("Nyx.xcodeproj/project.pbxproj")
    let line = try #require(
      project.split(separator: "\n").first { $0.contains("path = Config/Base.xcconfig;") })
    #expect(line.contains("/* Base.xcconfig */ = {isa = PBXFileReference;"))
    let reference = line.trimmingCharacters(in: .whitespaces).prefix(24)
    let list = try #require(
      section(of: project, after: "list for PBXProject \"Nyx\" */ = {", to: ");"))
    #expect(list.contains("buildConfigurations = ("))
    let configurations = list.matches(of: #/([0-9A-F]{24}) /\* (\w+) \*/#)
    #expect(configurations.map { String($0.output.2) } == ["Debug", "Release"])
    for configuration in configurations {
      let id = configuration.output.1
      let body = try #require(section(of: project, after: "\n\t\t\(id) /* ", to: "\n\t\t};"))
      #expect(body.contains("isa = XCBuildConfiguration;"), "\(id)")
      #expect(
        body.contains("baseConfigurationReference = \(reference) /* Base.xcconfig */;"), "\(id)")
    }

    // No target overrides the two, and the base sets them empty, then includes the mediator's file
    #expect(!project.contains("BASE_URL_WEBSOCKET"))
    #expect(!project.contains("FIXED_MEDIATOR_DID"))
    #expect(!project.contains("MEDIATOR_ONION_HOSTS="))
    #expect(
      try settings("Config/Base.xcconfig") == [
        "BASE_URL_WEBSOCKET =", "FIXED_MEDIATOR_DID =", "MEDIATOR_ONION_HOSTS =",
        "PAY_ISSUER_URL = https:/$()/pay.nyxchat.co", "PAY_CODE_ENTRY = NO",
        "DEVELOPMENT_TEAM = XM4HB4R326", "#include? \"Mediator.xcconfig\"",
      ])
    #expect(
      try settings("Config/Mediator.xcconfig.example") == [
        "BASE_URL_WEBSOCKET =", "FIXED_MEDIATOR_DID =", "MEDIATOR_ONION_HOSTS =",
      ])

    // The filled-in file stays out of version control
    let ignored = try text(".gitignore").split(separator: "\n").map(String.init)
    #expect(ignored.contains("/Config/Mediator.xcconfig"))
  }

  /// The text of the file at `path`, relative to the repository.
  private func text(_ path: String) throws -> String {
    try String(contentsOf: AppSources.repositoryRoot.appending(path: path), encoding: .utf8)
  }

  /// The text of `text` from the first `start` to the next `end` after it, or nil.
  private func section(of text: String, after start: String, to end: String) -> Substring? {
    guard let from = text.range(of: start),
      let to = text[from.upperBound...].range(of: end)
    else { return nil }
    return text[from.upperBound..<to.lowerBound]
  }

  /// The lines of the xcconfig file at `path` that are neither blank nor a comment.
  private func settings(_ path: String) throws -> [String] {
    try text(path).split(separator: "\n").map { $0.trimmingCharacters(in: .whitespaces) }
      .filter { !$0.isEmpty && !$0.hasPrefix("//") }
  }
}
