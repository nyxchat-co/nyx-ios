import Foundation
import Testing

/// Ported from nyx-android's `UnkeyedPinHashTest`, each case under its name there: a ratchet over
/// the app's sources with their comments blanked (`SourceScan`). The unkeyed SHA-256 hashers the
/// PIN was once stored with on Android, `CryptoUtils.hashPin`, `CryptoUtils.hashValue` and
/// `CryptoManager.hashValue`, were never ported, and no source of the app, its modules or the
/// extension names them, so none comes in under those names.
///
/// With the key vault there is no SHA-256 of a PIN at all: the PIN goes through Argon2id and the
/// device's MAC key into the KEK of the vault's PIN block (`PinKek`), and the stored record is the
/// marker `KeyVault.recordMarker`. Android finds the classes by reflection; Swift has none over a
/// type's methods, so the first case reads the declarations instead: no type of the sources is
/// called `CryptoUtils` or `CryptoManager`, and the PIN's key derivation and the vault name no
/// `SHA256` of their own PIN input but the HKDF and HMAC of the KEK.
struct UnkeyedPinHashTests {
  static var unkeyedHashers: Regex<Substring> { /\b(?:hashPin|hashValue|CryptoUtils)\b/ }

  static let pinKek = "Packages/NyxKit/Sources/NyxSecurity/Keys/PinKek.swift"

  @Test("CryptoUtils and CryptoManager hashValue are gone")
  func hashersAreGone() throws {
    let declaring = try SourceScan.files(
      matching:
        /\b(?:struct|class|enum|actor|protocol|typealias|extension)\s+(?:CryptoUtils|CryptoManager)\b/
    )
    #expect(declaring.isEmpty)
    let kek = try #require(try SourceScan.code(of: Self.pinKek))
    let hashers = kek.matches(of: /\bfunc\s+(hash\w*)/).map { String($0.output.1) }
    #expect(hashers == [])
  }

  @Test("the PIN reaches no plain SHA-256: only the vault's HKDF and HMAC, over the Argon2id key")
  func noPlainHashOfThePin() throws {
    // A plain digest of anything (`SHA256.hash(`) would be a hash of the PIN or of a value
    // derived from it, which a stolen record could be guessed against
    let hashing = try SourceScan.files(matching: /\bSHA(?:256|512)\.hash\(/)
    #expect(hashing.filter { $0.contains("/NyxSecurity/") } == [])
  }

  @Test("no main source names hashPin, hashValue or CryptoUtils")
  func noSourceNamesThem() throws {
    let found = try SourceScan.references(matching: Self.unkeyedHashers)

    #expect(found == [], "unkeyed PIN hasher named again:\n\(found.joined(separator: "\n"))")
  }

  @Test("the scan reads the whole main tree")
  func scanReadsTheWholeTree() throws {
    let paths = try SourceScan.paths()

    #expect(paths.contains(Self.pinKek))
    #expect(paths.contains("Packages/NyxKit/Sources/NyxSecurity/Keys/KeyVault.swift"))
    #expect(paths.contains("Packages/NyxLogic/Sources/NyxDomain/Auth/AuthUseCases.swift"))
    #expect(
      paths.contains("Packages/NyxKit/Sources/FeatureOnboarding/PinSetup/PinSetupViewModel.swift"))
    #expect(paths.contains("App/NyxApp.swift"))
    #expect(paths.contains("NotificationService/NotificationService.swift"))
    let setup = try #require(
      try SourceScan.code(of: "Packages/NyxLogic/Sources/NyxDomain/Auth/AuthUseCases.swift"))
    #expect(setup.contains(/\bstruct\s+SetupPinUseCase\b/))
  }

  @Test("the pattern catches a call and skips a comment")
  func patternCatchesACallAndSkipsAComment() {
    let source = """
      import Foundation

      import CryptoUtils

      // CryptoUtils.hashPin(pin) was the old way
      let a = CryptoUtils.hashPin(pin)
      let b = cryptoManager.hashValue(pin)
      let c = rehashPinCount
      """

    #expect(
      SourceScan.references(in: source, Self.unkeyedHashers)
        == [
          .init(line: 3, name: "CryptoUtils"), .init(line: 6, name: "CryptoUtils"),
          .init(line: 6, name: "hashPin"), .init(line: 7, name: "hashValue"),
        ])
  }
}
