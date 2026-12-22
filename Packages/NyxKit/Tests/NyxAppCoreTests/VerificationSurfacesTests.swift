import Foundation
import Testing

/// Where contact verification shows, as a ratchet over the sources: nyx-android's
/// `VerificationSurfacesTest`. A verified chat is marked in the contact sheet and nowhere else, and
/// nothing in the app says that a contact's identity changed: verification binds the two pairwise
/// DIDs, and a restore starts a chat over silently.
struct VerificationSurfacesTests {
  private static let screens = "Packages/NyxKit/Sources/Feature"

  @Test("the verified mark shows in the contact sheet only")
  func verifiedMarkInTheContactSheetOnly() throws {
    let users = try SourceScan.files(matching: /\bcontactInfoVerified\b/)
      .filter { !$0.hasSuffix("/L10nKey.swift") }

    #expect(users == ["Packages/NyxKit/Sources/FeatureChat/ContactInfo/ContactInfoSheet.swift"])
  }

  @Test("no screen reads the raw verified state of a chat")
  func noScreenReadsTheRawState() throws {
    let readers = try SourceScan.files(matching: /\bverifiedVia\b/)
      .filter { $0.hasPrefix(Self.screens) || $0.hasPrefix("Packages/NyxKit/Sources/NyxAppCore") }

    #expect(readers == [])
  }

  @Test("nothing says that an identity or a key changed, in code or in strings")
  func saysNothingOfAChangedIdentity() throws {
    let phrases = /(?i)identity[ _-]?changed|key[ _-]?changed|safety[ _-]?number|\bik[ _-]?changed/
    let inCode = try SourceScan.files(matching: phrases)
    let catalog = try String(
      contentsOf: AppSources.repositoryRoot.appending(
        path: "Packages/NyxLogic/Sources/NyxL10n/Resources/Localizable.xcstrings"),
      encoding: .utf8)

    #expect(inCode == [], "code that names a changed identity")
    #expect(!catalog.contains(phrases), "strings that name a changed identity")
  }

  @Test("the fingerprint is of the DID, and no identity key enters it")
  func fingerprintTakesNoKey() throws {
    let found = try SourceScan.code(
      of: "Packages/NyxCore/Sources/NyxProtocol/Bodies/Control/ContactFingerprint.swift")
    let source = try #require(found)

    #expect(source.contains("NyxContact/v1"))
    #expect(!source.contains(/\bik\b|identityKey|IdentityKey/))
  }
}
