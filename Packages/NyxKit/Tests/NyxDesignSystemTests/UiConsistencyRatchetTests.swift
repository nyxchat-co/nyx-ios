import Foundation
import Testing

/// Two rules of the app's look, held over the sources: every text input is `GlassTextField`, and
/// every PIN screen that can be left has the back arrow and no Cancel button.
@Suite
struct UiConsistencyRatchetTests {
  private static let sources: URL = {
    URL(filePath: #filePath)
      .deletingLastPathComponent()  // NyxDesignSystemTests
      .deletingLastPathComponent()  // Tests
      .deletingLastPathComponent()  // NyxKit
      .appending(path: "Sources", directoryHint: .isDirectory)
  }()

  /// The files under `Sources` with their code, comments left out, by path below `Sources`.
  private static func code() throws -> [String: String] {
    let files = try #require(
      FileManager.default.enumerator(at: sources, includingPropertiesForKeys: nil))
    var result: [String: String] = [:]
    let root = sources.path(percentEncoded: false)
    for case let url as URL in files where url.pathExtension == "swift" {
      let text = try String(contentsOf: url, encoding: .utf8)
      let code = text.split(separator: "\n", omittingEmptySubsequences: false)
        .filter { !$0.trimmingCharacters(in: .whitespaces).hasPrefix("//") }
        .joined(separator: "\n")
      let below = url.path(percentEncoded: false).dropFirst(root.count)
      result["/" + below.trimmingCharacters(in: CharacterSet(charactersIn: "/"))] = code
    }
    return result
  }

  /// The one file besides the field's own that draws a raw text input: the chat composer, whose
  /// field grows with the message and sits inside the glass of the composer.
  private static let rawFieldAllowlist = [
    "/NyxDesignSystem/Components/GlassTextField.swift",
    "/FeatureChat/ChatComposer.swift",
  ]

  @Test(
    "should draw no raw TextField, SecureField or TextEditor outside GlassTextField and the composer"
  )
  func noRawTextInputs() throws {
    let raw = try Regex(#"\b(TextField|SecureField|TextEditor)\("#)
    let offenders = try Self.code()
      .filter { path, text in
        !Self.rawFieldAllowlist.contains(path) && text.contains(raw)
      }
      .keys.sorted()
    #expect(offenders.isEmpty, "raw text inputs in \(offenders)")
  }

  @Test("should have the back arrow, and no Cancel button, on every PIN screen that can be left")
  func pinScreensHaveBackAndNoCancel() throws {
    let code = try Self.code()
    let leavable = [
      "/NyxDesignSystem/PinStepUp/PinStepUpHost.swift",
      "/FeatureOnboarding/PinSetup/PinSetupScreen.swift",
      "/FeatureOnboarding/PinSetup/ChangePinScreen.swift",
      "/FeatureOnboarding/PinSetup/DuressPinScreen.swift",
    ]
    for path in leavable {
      let text = try #require(code[path], "\(path)")
      #expect(text.contains("PinBackButton("), "\(path) has no back arrow")
      #expect(!text.contains("backupActionCancel"), "\(path) has a Cancel button")
    }
    let entry = try #require(code["/NyxDesignSystem/Components/PinEntryBody.swift"])
    #expect(!entry.contains("aboveKeys"), "PinEntryBody keeps a row for a Cancel button")
  }

  @Test("should leave the lock screen without a back arrow")
  func lockScreenHasNoBack() throws {
    let login = try #require(try Self.code()["/FeatureLock/Login/LoginView.swift"])
    #expect(!login.contains("PinBackButton"))
  }
}
