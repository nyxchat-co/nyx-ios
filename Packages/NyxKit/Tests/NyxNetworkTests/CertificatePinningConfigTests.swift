import Foundation
import NyxFoundation
import NyxTestSupport
import Testing

@testable import NyxNetwork

/// `CertificatePinningConfig`, `CertificatePin` and `CertificatePins` against nyx-android's
/// `CertificatePinningConfig.kt`, and `CertificatePinningValidator` against its validator.
@Suite
struct CertificatePinningConfigTests {
  private static func date(_ text: String) throws -> Date {
    try #require(ISO8601DateFormatter().date(from: text))
  }

  private static let pin = "sha256/" + Data(repeating: 1, count: 32).base64EncodedString()

  @Test("a pin is valid strictly after its activation and strictly before its expiration")
  func pinValidity() {
    let pin = CertificatePin(
      pin: Self.pin, activationDate: Date(timeIntervalSince1970: 100),
      expirationDate: Date(timeIntervalSince1970: 200))

    #expect(!pin.isValid(at: Date(timeIntervalSince1970: 100)))
    #expect(pin.isValid(at: Date(timeIntervalSince1970: 100.01)))
    #expect(pin.isValid(at: Date(timeIntervalSince1970: 199.99)))
    #expect(!pin.isValid(at: Date(timeIntervalSince1970: 200)))
    // Compared in whole milliseconds, as java.util.Date compares
    #expect(!pin.isValid(at: Date(timeIntervalSince1970: 100.0009)))
    #expect(CertificatePin(pin: Self.pin).isValid(at: .distantFuture))
  }

  @Test("the valid pins are those valid at the date, in their order")
  func validPins() throws {
    let config = CertificatePins.mediatorConfig
    let all = config.pins.map(\.pin)

    #expect(config.validPins(at: try Self.date("2026-11-02T00:00:00Z")) == all)
    // Root X1 runs to 2035-06-04, X2 to 2040-09-17, Root YE and Root YR to 2045-09-02
    #expect(config.validPins(at: try Self.date("2036-06-01T00:00:00Z")) == Array(all.dropFirst()))
    #expect(config.validPins(at: try Self.date("2041-01-01T00:00:00Z")) == Array(all.suffix(2)))
    #expect(config.validPins(at: try Self.date("2046-01-01T00:00:00Z")).isEmpty)
    // Root X2 starts on 2020-09-04, Root YE and Root YR on 2025-09-03
    #expect(config.validPins(at: try Self.date("2020-01-01T00:00:00Z")) == [all[0]])
    #expect(config.validPins(at: try Self.date("2015-06-01T00:00:00Z")).isEmpty)
  }

  @Test("pins expire soon when one expires before the threshold, which wraps as a Kotlin Int does")
  func expiringSoon() throws {
    let config = CertificatePins.mediatorConfig

    #expect(!config.hasExpiringSoonPins(now: try Self.date("2026-11-02T00:00:00Z")))
    // Root X1 expires on 2035-06-04T11:04:38Z
    #expect(config.hasExpiringSoonPins(now: try Self.date("2035-05-06T00:00:00Z")))
    #expect(!config.hasExpiringSoonPins(now: try Self.date("2035-05-04T00:00:00Z")))
    // 24,855 days fit a 32-bit Int of seconds; 24,856 wrap to a negative threshold
    let now = try Self.date("2026-11-02T00:00:00Z")
    #expect(config.hasExpiringSoonPins(daysThreshold: 24_855, now: now))
    #expect(!config.hasExpiringSoonPins(daysThreshold: 24_856, now: now))
  }

  @Test("the app pins the mediator and the issuer, and the blob client's host is the mediator")
  func appConfigs() {
    #expect(
      CertificatePins.allConfigs().map(\.domain) == ["mediator.nyxchat.co", "pay.nyxchat.co"])
    #expect(CertificatePins.blobHostConfigs.map(\.domain) == ["mediator.nyxchat.co"])
    #expect(!CertificatePins.mediatorConfig.includeSubdomains)
    #expect(!CertificatePins.mediatorConfig.enforceInDebug)
  }

  // MARK: - CertificatePinningValidator

  @Test("the app's configuration is valid today, with no warning")
  func validatorToday() throws {
    let sink = RecordingLogSink()
    let validator = CertificatePinningValidator(log: sink.log(.network))

    let result = validator.validatePinConfiguration(now: try Self.date("2026-11-02T00:00:00Z"))

    #expect(result.isValid)
    #expect(result.domainResults.map(\.domain) == ["mediator.nyxchat.co", "pay.nyxchat.co"])
    #expect(result.domainResults.allSatisfy { $0.errors.isEmpty && $0.warnings.isEmpty })
    #expect(
      sink.messages == [
        "Certificate pinning valid for mediator.nyxchat.co",
        "Certificate pinning valid for pay.nyxchat.co",
      ])
  }

  @Test("pins about to expire are a warning; no pin valid now is an error")
  func validatorExpiry() throws {
    let validator = CertificatePinningValidator(log: RecordingLogSink().log(.network))

    let calm = validator.validatePinConfiguration(now: try Self.date("2026-11-02T00:00:00Z"))
    #expect(calm.domainResults.first?.warnings == [])
    // The Gen-Y roots run to 2045-09-02, the last of the mediator's pins
    let expiring = validator.validatePinConfiguration(now: try Self.date("2045-08-20T00:00:00Z"))
    #expect(expiring.isValid)
    #expect(expiring.domainResults.first?.warnings == ["Certificate pins expiring within 30 days"])

    let sink = RecordingLogSink()
    let expired = CertificatePinningValidator(log: sink.log(.network))
      .validatePinConfiguration(now: try Self.date("2046-01-01T00:00:00Z"))
    #expect(!expired.isValid)
    #expect(expired.domainResults.first?.errors == ["No valid certificate pins for current date"])
    #expect(
      sink.entries.first
        == .init(
          level: .error, category: "network",
          message:
            "Certificate pinning INVALID for mediator.nyxchat.co: [No valid certificate pins for current date]"
        ))
  }

  @Test("a configuration with no pin, or a malformed one, is invalid, with Android's messages")
  func validatorMalformed() throws {
    let validator = CertificatePinningValidator(log: RecordingLogSink().log(.network))
    let now = try Self.date("2026-11-02T00:00:00Z")

    let empty = validator.validateDomainConfig(
      CertificatePinningConfig(domain: "example.com", pins: []), now: now)
    #expect(!empty.isValid)
    #expect(
      empty.errors == [
        "No certificate pins configured", "No valid certificate pins for current date",
      ])
    #expect(
      empty.warnings == ["Only 0 pin(s) configured. Best practice is to have at least 2 pins."])

    let malformed = validator.validateDomainConfig(
      CertificatePinningConfig(
        domain: "example.com",
        pins: [CertificatePin(pin: "sha1/abc"), CertificatePin(pin: Self.pin)]),
      now: now)
    #expect(malformed.errors == ["Invalid pin format: sha1/abc"])
    #expect(malformed.warnings.isEmpty)
  }

  @Test("a pin's format is sha256/ and 44 characters ending in =, counted in UTF-16 code units")
  func pinFormat() {
    #expect(CertificatePinningValidator.isValidPinFormat(Self.pin))
    #expect(
      !CertificatePinningValidator.isValidPinFormat("sha256/" + String(repeating: "A", count: 44)))
    #expect(
      !CertificatePinningValidator.isValidPinFormat(
        "sha1/" + String(repeating: "A", count: 45) + "="))
    #expect(!CertificatePinningValidator.isValidPinFormat(Self.pin + "="))
    // An e and a combining acute are two code units, one Character
    let combining = "sha256/" + String(repeating: "A", count: 41) + "e\u{301}="
    #expect(CertificatePinningValidator.isValidPinFormat(combining))
  }
}

/// The mediator's pin set: `mediator.nyxchat.co`, behind Caddy with Let's Encrypt, pinned to the
/// four ISRG roots its chain can end at, as nyx-android's `CertificatePinsTest`. It is the only host
/// pinned: no blob travels anywhere else.
@Suite
struct CertificatePinsTests {
  private let mediator = CertificatePins.mediatorConfig

  private static func date(_ text: String) throws -> Date {
    try #require(ISO8601DateFormatter().date(from: text))
  }

  @Test("should pin the exact mediator host and no subdomain")
  func exactHost() {
    #expect(mediator.domain == "mediator.nyxchat.co")
    #expect(!mediator.includeSubdomains)
    #expect(!mediator.enforceInDebug)
  }

  @Test("should carry the four ISRG roots and nothing else")
  func fourRoots() {
    #expect(
      Set(mediator.pins.map(\.pin)) == [
        "sha256/C5+lpZ7tcVwmwQIMcRtPbsQtWLABXhQzejna0wHFr8M=",  // ISRG Root X1
        "sha256/diGVwiVYbubAI3RW4hB9xU8e/CH2GnkuvVFZE8zmgzI=",  // ISRG Root X2
        "sha256/sCkq5UWXjg+7mKu9lMhhYF5bGLsy7VI/UNW3tccdR7w=",  // Root YE
        "sha256/fk6IOKit1ild5647BH06ujSIq5XbCgqlbYl6ANhhi88=",  // Root YR
      ])
    #expect(mediator.pins.count == 4)
  }

  @Test("should not pin an intermediate, which Let's Encrypt rotates")
  func noIntermediate() {
    // YE2, the intermediate in the live chain
    #expect(
      !mediator.pins.contains { $0.pin == "sha256/s/tdAOmUzd8syaTuqfgGvFcn6DzA5Cmb+Vby1ST+U3Y=" })
  }

  @Test("should hold well-formed pins, each described and dated")
  func wellFormed() throws {
    for pin in mediator.pins {
      #expect(pin.pin.hasPrefix("sha256/"), "\(pin.pin)")
      let digest = try #require(Data(base64Encoded: String(pin.pin.dropFirst("sha256/".count))))
      #expect(digest.count == 32, "\(pin.pin)")
      #expect(pin.pin.hasSuffix("="), "\(pin.pin)")
      #expect(!(pin.description ?? "").trimmingCharacters(in: .whitespaces).isEmpty, "\(pin.pin)")
      let activation = try #require(pin.activationDate)
      let expiration = try #require(pin.expirationDate)
      #expect(activation < expiration, "\(pin.pin)")
    }
    #expect(Set(mediator.pins.map(\.pin)).count == mediator.pins.count)
  }

  @Test("should have each pin dated to its certificate's validity, in whole milliseconds")
  func certificateDates() throws {
    let byPin = Dictionary(uniqueKeysWithValues: mediator.pins.map { ($0.pin, $0) })
    let x1 = try #require(byPin["sha256/C5+lpZ7tcVwmwQIMcRtPbsQtWLABXhQzejna0wHFr8M="])
    let x2 = try #require(byPin["sha256/diGVwiVYbubAI3RW4hB9xU8e/CH2GnkuvVFZE8zmgzI="])
    let yr = try #require(byPin["sha256/fk6IOKit1ild5647BH06ujSIq5XbCgqlbYl6ANhhi88="])

    #expect(x1.activationDate == (try Self.date("2015-06-04T11:04:38Z")))
    #expect(x1.expirationDate == (try Self.date("2035-06-04T11:04:38Z")))
    #expect(x2.activationDate == (try Self.date("2020-09-04T00:00:00Z")))
    #expect(x2.expirationDate == (try Self.date("2040-09-17T16:00:00Z")))
    #expect(yr.activationDate == (try Self.date("2025-09-03T00:00:00Z")))
    #expect(yr.expirationDate == (try Self.date("2045-09-02T23:59:59Z")))
  }

  @Test("should not have an expired or not yet active pin today")
  func validToday() throws {
    let now = try Self.date("2026-11-23T00:00:00Z")
    #expect(mediator.validPins(at: now).count == 4)
    for pin in mediator.pins {
      #expect(pin.isValid(at: now), "\(pin.pin)")
      #expect(try #require(pin.expirationDate) > now, "\(pin.pin)")
    }
  }

  @Test("should keep every pin valid for at least a year, so a release does not outlive them")
  func validForAYear() throws {
    let now = Date()
    let inAYear = now.addingTimeInterval(365 * 24 * 60 * 60)
    #expect(mediator.validPins(at: inAYear).count == 4)
    #expect(!mediator.hasExpiringSoonPins(daysThreshold: 365, now: now))
  }

  @Test("should pass the app's own pin validator for every configured host, with no warning")
  func passesValidator() {
    let result = CertificatePinningValidator().validatePinConfiguration()

    #expect(result.isValid, "\(result.domainResults)")
    #expect(Set(result.domainResults.map(\.domain)) == ["mediator.nyxchat.co", "pay.nyxchat.co"])
    #expect(result.domainResults.first { $0.domain == "mediator.nyxchat.co" }?.warnings == [])
  }

  @Test("should give the mediator config for the mediator host only")
  func configForMediator() {
    #expect(CertificatePins.configForDomain("mediator.nyxchat.co") == mediator)
    #expect(CertificatePins.configForDomain("Mediator.NyxChat.co") == mediator)
  }

  @Test("the issuer is pinned to the mediator's four roots, that host only")
  func issuerConfig() {
    let pay = CertificatePins.payConfig

    #expect(CertificatePins.configForDomain("PAY.nyxchat.co") == pay)
    #expect(pay.pins.map(\.pin) == mediator.pins.map(\.pin))
    #expect(!pay.includeSubdomains)
    #expect(CertificatePins.configForDomain("a.pay.nyxchat.co") == nil)
  }

  @Test("should give no config for a subdomain, a lookalike or a parent of the mediator host")
  func noConfigForLookalikes() {
    for host in [
      "a.mediator.nyxchat.co", "evil-mediator.nyxchat.co", "mediator.nyxchat.co.evil.example",
      "nyxchat.co", "www.nyxchat.co", "",
    ] {
      #expect(CertificatePins.configForDomain(host) == nil, "\(host)")
    }
  }

  @Test("should match a host's letter case as Kotlin's equals(ignoreCase) does, per code unit")
  func kotlinCaseRule() {
    // Kotlin folds a dotless i and a long s onto i and s, so those spellings reach the same config
    #expect(CertificatePins.configForDomain("med\u{131}ator.nyxchat.co") == mediator)
    // A character outside the Basic Multilingual Plane, or one that is not a case of a letter of the
    // host, matches nothing
    #expect(CertificatePins.configForDomain("mediator.nyxchat.c\u{F4}") == nil)
  }

  @Test("should give no config for a retired host")
  func noConfigForCloudRun() {
    for host in [
      "navia-abc.example.net", "example.net", "a.b.example.net",
    ] {
      #expect(CertificatePins.configForDomain(host) == nil, "\(host)")
    }
  }

  @Test("should give no config for the retired gcs host or any other Google name")
  func noConfigForStorage() {
    for host in [
      "storage.googleapis.com", "www.googleapis.com", "storage.googleapis.com.evil.example",
      "evil.storage.googleapis.com", "\u{17F}torage.googleapis.com",
    ] {
      #expect(CertificatePins.configForDomain(host) == nil, "\(host)")
    }
  }

  @Test(
    "should list the mediator and the payment issuer as the app's configs, and the mediator alone as the blob hosts"
  )
  func listsConfigs() {
    #expect(CertificatePins.allConfigs() == [mediator, CertificatePins.payConfig])
    #expect(CertificatePins.blobHostConfigs == [mediator])
  }

  @Test("should make the pinner pin the mediator host and no subdomain of it")
  func pinnerPinsMediatorOnly() throws {
    let now = Date()
    let pinner = try CertificatePinner().adding(mediator.domain, pins: mediator.validPins(at: now))

    #expect(
      Set(pinner.findMatchingPins("mediator.nyxchat.co").map(\.description))
        == Set(mediator.validPins(at: now)))
    for host in ["a.mediator.nyxchat.co", "nyxchat.co", "navia-abc.example.net"] {
      #expect(pinner.findMatchingPins(host).isEmpty, "\(host)")
    }
  }
}

/// `App/Info.plist` pins through ATS (`NSPinnedDomains`) the hosts and the keys `CertificatePins`
/// pins in the app's session, so the two cannot drift apart.
@Suite
struct ATSPinParityTests {
  /// The root of the nyx-ios repository, through `#filePath`.
  private static let repositoryRoot = URL(filePath: #filePath)
    .deletingLastPathComponent()  // Tests/NyxNetworkTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // Packages/NyxKit
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // the repository

  private struct PinnedDomain: Equatable {
    var includesSubdomains: Bool
    var pins: Set<String>
  }

  private func pinnedDomains() throws -> [String: PinnedDomain] {
    let url = Self.repositoryRoot.appending(path: "App/Info.plist")
    let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil)
    let info = try #require(plist as? [String: Any])
    let ats = try #require(info["NSAppTransportSecurity"] as? [String: Any])
    let domains = try #require(ats["NSPinnedDomains"] as? [String: [String: Any]])
    return try domains.mapValues { domain in
      let identities = try #require(domain["NSPinnedCAIdentities"] as? [[String: String]])
      return PinnedDomain(
        includesSubdomains: domain["NSIncludesSubdomains"] as? Bool ?? false,
        pins: Set(identities.compactMap { $0["SPKI-SHA256-BASE64"] }.map { "sha256/" + $0 }))
    }
  }

  @Test("ATS pins every host of CertificatePins, and no other, with the same keys")
  func parity() throws {
    let domains = try pinnedDomains()

    #expect(Set(domains.keys) == ["mediator.nyxchat.co", "pay.nyxchat.co"])
    #expect(
      domains["mediator.nyxchat.co"]
        == PinnedDomain(
          includesSubdomains: CertificatePins.mediatorConfig.includeSubdomains,
          pins: Set(CertificatePins.mediatorConfig.pins.map(\.pin))))
  }

  @Test("no ATS domain lists a pin twice, so each of its entries is a pin of its own")
  func pinsAreDistinct() throws {
    let url = Self.repositoryRoot.appending(path: "App/Info.plist")
    let plist = try PropertyListSerialization.propertyList(from: Data(contentsOf: url), format: nil)
    let info = try #require(plist as? [String: Any])
    let ats = try #require(info["NSAppTransportSecurity"] as? [String: Any])
    let domains = try #require(ats["NSPinnedDomains"] as? [String: [String: Any]])
    for (name, domain) in domains {
      let identities = try #require(domain["NSPinnedCAIdentities"] as? [[String: String]])
      #expect(
        identities.count == Set(identities.compactMap { $0["SPKI-SHA256-BASE64"] }).count, "\(name)"
      )
    }
  }

  @Test("ATS and CertificatePins pin the mediator's host, that host only")
  func pinsTheMediatorHost() throws {
    let domains = try pinnedDomains()
    let endpoint = try #require(
      MediatorEndpoint(
        webSocketURL: "wss://mediator.nyxchat.co/ws", mediatorDID: "did:peer:2.Vz6MkTestSigningKey"
      ))
    let host = try #require(endpoint.webSocketURL.host())

    // ATS pins a domain and, with NSIncludesSubdomains, every host under it
    let covering = domains.filter {
      host == $0.key || ($0.value.includesSubdomains && host.hasSuffix("." + $0.key))
    }
    #expect(covering.keys.sorted() == ["mediator.nyxchat.co"])
    #expect(covering["mediator.nyxchat.co"]?.includesSubdomains == false)
    #expect(CertificatePins.configForDomain(host) == CertificatePins.mediatorConfig)
  }

  @Test("neither ATS nor CertificatePins pin a subdomain of the mediator or a retired host")
  func pinsNoOtherHost() throws {
    let domains = try pinnedDomains()

    for host in ["a.mediator.nyxchat.co", "nyxchat.co", "navia-abc.example.net"] {
      let covering = domains.filter {
        host == $0.key || ($0.value.includesSubdomains && host.hasSuffix("." + $0.key))
      }
      #expect(covering.isEmpty, "ATS pins \(host)")
      #expect(CertificatePins.configForDomain(host) == nil, "CertificatePins pins \(host)")
    }
  }
}

/// The mediator a build names (`Config/Mediator.xcconfig.example`, and `Config/Mediator.xcconfig`
/// where one is filled in) is the host the app pins: nyx-android's `verifyReleaseMediatorUrl`, which
/// fails a release build whose `BASE_URL_WEBSOCKET` is not a `wss` URL at the pinned host. The
/// socket refuses any other host at run time (`PinnedSession.refusal(for:)`), so this holds the two
/// files to it before a build ships a mediator that never connects.
@Suite
struct BuildMediatorHostTests {
  private static let config = URL(filePath: #filePath)
    .deletingLastPathComponent()  // Tests/NyxNetworkTests
    .deletingLastPathComponent()  // Tests
    .deletingLastPathComponent()  // Packages/NyxKit
    .deletingLastPathComponent()  // Packages
    .deletingLastPathComponent()  // the repository
    .appending(path: "Config", directoryHint: .isDirectory)

  /// The websocket URL `file` sets, in an xcconfig's `/$()/` spelling of `//`; nil when the file is
  /// not there or sets none.
  private static func websocketURL(_ file: String) throws -> String? {
    let url = config.appending(path: file)
    guard FileManager.default.fileExists(atPath: url.path(percentEncoded: false)) else {
      return nil
    }
    let line = try String(contentsOf: url, encoding: .utf8)
      .split(separator: "\n")
      .first { $0.hasPrefix("BASE_URL_WEBSOCKET") && !$0.hasPrefix("//") }
    guard let line, let equals = line.firstIndex(of: "=") else { return nil }
    let value = line[line.index(after: equals)...].trimmingCharacters(in: .whitespaces)
    return value.replacingOccurrences(of: "/$()/", with: "//")
  }

  private func expectPinnedWss(_ url: String?, _ file: String) throws {
    guard let url, !url.isEmpty else { return }
    let parsed = try #require(URL(string: url), "\(file) names no URL")
    #expect(parsed.scheme == "wss", "\(file) is not a wss URL")
    let host = try #require(parsed.host(), "\(file) names no host")
    #expect(
      CertificatePins.configForDomain(host) != nil,
      "\(file) names \(host), which no pin names (pinned: \(CertificatePins.allConfigs().map(\.domain)))"
    )
  }

  @Test("the example names a wss URL at the pinned host")
  func example() throws {
    let example = try #require(try Self.websocketURL("Mediator.xcconfig.example"))
    #expect(example.isEmpty)
    let text = try String(
      contentsOf: Self.config.appending(path: "Mediator.xcconfig.example"), encoding: .utf8)
    #expect(text.contains("wss:/$()/\(CertificatePins.mediatorConfig.domain)/ws"))
  }

  @Test("the build's own mediator file, where there is one, names a wss URL at the pinned host")
  func buildFile() throws {
    try expectPinnedWss(try Self.websocketURL("Mediator.xcconfig"), "Config/Mediator.xcconfig")
  }
}
