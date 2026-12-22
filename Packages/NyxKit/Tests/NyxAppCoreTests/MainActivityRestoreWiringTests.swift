import Foundation
import Testing

/// nyx-android's `MainActivityRestoreWiringTest`: the app starts every new process on the PIN the
/// way `SimulatedProcess` does in `ProcessDeathRestoreTests`. Android's ratchet pins the calls
/// `MainActivity` makes to clean its intent and keep an earlier process's state out. The app has
/// nothing to clean, since it opts into no restoration and takes only the invite link; this
/// ratchet keeps it so. It reads the app's sources (`App/` and NyxAppCore) with their comments blanked, the app's
/// `Info.plist` and its entitlements, and fails when one of them brings in a way back into a
/// screen past the PIN:
///
/// - a scene's or a view's restoration: `@SceneStorage`, `NSUserActivity` and its handlers
///   (`onContinueUserActivity`, `userActivity(_:`), `restorationIdentifier`, UIKit's state
///   restoration (`shouldRestoreSecureApplicationState`, `shouldSaveSecureApplicationState`);
/// - a URL that opens the app on a screen: `onOpenURL`, `handlesExternalEvents`, the app
///   delegate's `application(_:open:options:)` (`open url:`), a URL type in `Info.plist`
///   (`CFBundleURLTypes`), the activity types it continues (`NSUserActivityTypes`), or associated
///   domains in the entitlements.
///
/// The one URL the app takes is the invite link, `https://invite.nyxchat.co/i#<payload>`, as nyx-
/// android's `InviteLinkActivity` takes it: `AppRootView` hands it to `InviteLinkEntry`, which
/// parks the invite in memory (`PendingInviteStore`) and opens no screen of its own; the main
/// screen, past the PIN, asks "Add <name>?". So the ratchet lets through exactly the two handlers
/// of `inviteLinkHandlers` and the one associated domain, `applinks:invite.nyxchat.co`, and
/// reports any other.
struct MainActivityRestoreWiringTests {
  @Test("should restore nothing and take no URL in the app's sources, Info.plist and entitlements")
  func appIsWired() throws {
    let problems = try wiringProblems(
      sources: AppSources.read(), infoPlist: AppSources.plist("App/Info.plist"),
      entitlements: AppSources.plist("App/Nyx.entitlements"))
    #expect(problems == [])
  }

  @Test("should report nothing for an app wired as the probe is")
  func wiredReportsNothing() {
    #expect(
      wiringProblems(sources: ["NyxApp.swift": Self.wired], infoPlist: [:], entitlements: [:]) == []
    )
  }

  @Test("should report a scene's saved state")
  func reportsSceneStorage() {
    let source = Self.wired.replacing(
      Self.body, with: "  @SceneStorage(\"route\") private var route = \"\"\n" + Self.body)
    #expect(
      wiringProblems(sources: ["NyxApp.swift": source], infoPlist: [:], entitlements: [:])
        == ["NyxApp.swift restores state an earlier process saved: @SceneStorage"])
  }

  @Test(
    "should report a URL handled by a view and a continued user activity",
    arguments: [
      (".onOpenURL { _ in }", "NyxApp.swift opens a screen from a URL: onOpenURL"),
      (
        ".onContinueUserActivity(\"chat\") { _ in }",
        "NyxApp.swift restores state an earlier process saved: onContinueUserActivity"
      ),
    ])
  func reportsAHandlerOnTheRoot(modifier: String, problem: String) {
    let source = Self.wired.replacing(
      "AppRootView(shell: shell)", with: "AppRootView(shell: shell)" + modifier)
    #expect(
      wiringProblems(sources: ["NyxApp.swift": source], infoPlist: [:], entitlements: [:])
        == [problem])
  }

  @Test("should let through the invite link's two handlers and its domain, and no other")
  func letsTheInviteLinkThrough() {
    let source = Self.wired.replacing(
      "AppRootView(shell: shell)",
      with: "AppRootView(shell: shell)\n" + inviteLinkHandlers.joined(separator: "\n"))
    #expect(
      wiringProblems(
        sources: ["NyxApp.swift": source], infoPlist: [:],
        entitlements: [inviteDomainsKey: [inviteDomain]]) == [])
    #expect(
      wiringProblems(
        sources: ["NyxApp.swift": source], infoPlist: [:],
        entitlements: [inviteDomainsKey: [inviteDomain, "applinks:nyx.example"]])
        == ["the entitlements declare \(inviteDomainsKey)"])
    let other = source.replacing("shell.inviteLinks.open($0)", with: "shell.router.open($0)")
    #expect(
      wiringProblems(sources: ["NyxApp.swift": other], infoPlist: [:], entitlements: [:])
        == ["NyxApp.swift opens a screen from a URL: onOpenURL"])
  }

  @Test("should report a URL type, an activity type and associated domains")
  func reportsBundleSettings() {
    let problems = wiringProblems(
      sources: ["NyxApp.swift": Self.wired],
      infoPlist: [
        "CFBundleURLTypes": [["CFBundleURLSchemes": ["nyx"]]], "NSUserActivityTypes": ["chat"],
      ],
      entitlements: ["com.apple.developer.associated-domains": ["applinks:nyx.example"]])
    #expect(
      problems == [
        "Info.plist declares CFBundleURLTypes",
        "Info.plist declares NSUserActivityTypes",
        "the entitlements declare com.apple.developer.associated-domains",
      ])
  }

  @Test("should not count the calls written in comments")
  func ignoresComments() {
    let source =
      "// .onOpenURL { url in route(url) }\n/* @SceneStorage(\"route\") */\n"
      + "/// NSUserActivity is not used.\n" + Self.wired
    #expect(
      wiringProblems(sources: ["NyxApp.swift": source], infoPlist: [:], entitlements: [:]) == [])
  }

  /// An app wired as `NyxApp` is.
  static let body = "  var body: some Scene {\n"
  static let wired = """
    import NyxAppCore
    import SwiftUI

    @main
    struct NyxApp: App {
      @UIApplicationDelegateAdaptor(NyxAppDelegate.self) private var delegate

      var body: some Scene {
        WindowGroup {
          if let shell = delegate.shell {
            AppRootView(shell: shell)
          } else {
            AppStartFailedView()
          }
        }
      }
    }
    """
}

/// What in `sources`, keyed by file name, `infoPlist` and `entitlements` brings in a way back into
/// a screen past the PIN, one line per problem; empty when there is none.
private func wiringProblems(
  sources: [String: String], infoPlist: [String: Any], entitlements: [String: Any]
) -> [String] {
  var problems: [String] = []
  for (name, source) in sources.sorted(by: { $0.key < $1.key }) {
    var code = blankComments(source)
    for handler in inviteLinkHandlers { code = code.replacing(handler, with: "") }
    for token in restorationTokens where code.contains(token) {
      problems.append("\(name) restores state an earlier process saved: \(token)")
    }
    for token in urlTokens where code.contains(token) {
      problems.append("\(name) opens a screen from a URL: \(token)")
    }
  }
  for key in ["CFBundleURLTypes", "NSUserActivityTypes"] where infoPlist[key] != nil {
    problems.append("Info.plist declares \(key)")
  }
  if let declared = entitlements[inviteDomainsKey], !isInviteDomainOnly(declared) {
    problems.append("the entitlements declare \(inviteDomainsKey)")
  }
  return problems
}

private let inviteDomainsKey = "com.apple.developer.associated-domains"
private let inviteDomain = "applinks:invite.nyxchat.co"

private func isInviteDomainOnly(_ declared: Any) -> Bool {
  (declared as? [String]) == [inviteDomain]
}

/// The two statements of `AppRootView` that take the invite link, as they are written there: a
/// Universal Link arrives as a URL and as a browsing activity.
private let inviteLinkHandlers = [
  ".onOpenURL { shell.inviteLinks.open($0) }",
  ".onContinueUserActivity(NSUserActivityTypeBrowsingWeb) "
    + "{ shell.inviteLinks.open($0.webpageURL) }",
]

private let restorationTokens = [
  "@SceneStorage", "NSUserActivity", "onContinueUserActivity", "userActivity(_:",
  "restorationIdentifier", "shouldRestoreSecureApplicationState",
  "shouldSaveSecureApplicationState",
]

private let urlTokens = ["onOpenURL", "handlesExternalEvents", "open url:"]

/// `source` with its comments replaced by spaces, line breaks kept: `//` to the end of the line,
/// and `/* */`. String literals are read as code, as `LayerSources.blankComments` reads them.
func blankComments(_ source: String) -> String {
  let slash = UInt8(ascii: "/")
  let star = UInt8(ascii: "*")
  let newline = UInt8(ascii: "\n")
  let space = UInt8(ascii: " ")
  var bytes = Array(source.utf8)
  var index = 0
  while index < bytes.count - 1 {
    if bytes[index] == slash, bytes[index + 1] == slash {
      while index < bytes.count, bytes[index] != newline {
        bytes[index] = space
        index += 1
      }
    } else if bytes[index] == slash, bytes[index + 1] == star {
      bytes[index] = space
      bytes[index + 1] = space
      index += 2
      while index < bytes.count,
        !(bytes[index] == star && index + 1 < bytes.count && bytes[index + 1] == slash)
      {
        if bytes[index] != newline { bytes[index] = space }
        index += 1
      }
      for end in index..<min(index + 2, bytes.count) { bytes[end] = space }
      index += 2
    } else {
      index += 1
    }
  }
  return String(decoding: bytes, as: UTF8.self)
}

/// The app's files, read from the source tree through `#filePath`, as `EntitlementsTests` reads
/// them.
enum AppSources {
  static let repositoryRoot: URL = {
    let root = URL(filePath: #filePath)
      .deletingLastPathComponent()  // Tests/NyxAppCoreTests
      .deletingLastPathComponent()  // Tests
      .deletingLastPathComponent()  // Packages/NyxKit
      .deletingLastPathComponent()  // Packages
      .deletingLastPathComponent()  // the repository
    // FileManager's enumerator hands out real paths (/private/tmp for a checkout under /tmp), and
    // the scans cut the root off them as text, so the root takes the same spelling. realpath, as
    // URL.resolvingSymlinksInPath drops a leading /private instead.
    guard let real = realpath(root.path(percentEncoded: false), nil) else { return root }
    defer { free(real) }
    return URL(filePath: String(cString: real), directoryHint: .isDirectory)
  }()

  /// The Swift sources of `App/` and of NyxAppCore, by their path in the repository.
  static func read() throws -> [String: String] {
    var sources: [String: String] = [:]
    for directory in ["App", "Packages/NyxKit/Sources/NyxAppCore"] {
      let root = repositoryRoot.appending(path: directory, directoryHint: .isDirectory)
      let files = try #require(
        FileManager.default.enumerator(at: root, includingPropertiesForKeys: nil))
      for case let url as URL in files where url.pathExtension == "swift" {
        let path =
          directory + "/"
          + url.path(percentEncoded: false)
          .replacingOccurrences(of: root.path(percentEncoded: false), with: "")
        sources[path] = try String(contentsOf: url, encoding: .utf8)
      }
    }
    #expect(sources.keys.contains("App/NyxApp.swift"))
    return sources
  }

  /// The property list at `path`, relative to the repository.
  static func plist(_ path: String) throws -> [String: Any] {
    let data = try Data(contentsOf: repositoryRoot.appending(path: path))
    return try #require(
      try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any])
  }
}
