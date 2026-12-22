import CryptoKit
import Foundation
import NyxFoundation
import NyxTestSupport
import Testing

@testable import NyxNetwork

/// `CertificatePinner`: OkHttp's host patterns, its pin syntax, its chain check, and the pinner of
/// the app's session (`CertificatePinner.app()`), as nyx-android's `NetworkModule` builds it.
@Suite
struct CertificatePinnerTests {
  private static let pin = "sha256/" + Data(repeating: 1, count: 32).base64EncodedString()
  private static let otherPin = "sha256/" + Data(repeating: 2, count: 32).base64EncodedString()

  private static func date(_ text: String) throws -> Date {
    try #require(ISO8601DateFormatter().date(from: text))
  }

  @Test("an exact pattern matches its host only")
  func exactPattern() {
    let pattern = "storage.googleapis.com"
    #expect(CertificatePinner.matches("storage.googleapis.com", pattern: pattern))
    #expect(!CertificatePinner.matches("evil.storage.googleapis.com", pattern: pattern))
    #expect(!CertificatePinner.matches("storage.googleapis.com.evil.example", pattern: pattern))
    #expect(!CertificatePinner.matches("googleapis.com", pattern: pattern))
  }

  @Test("a *. pattern matches exactly one label in front of its domain, as OkHttp's does")
  func singleWildcard() {
    let pattern = "*.example.org"
    #expect(CertificatePinner.matches("mediator.example.org", pattern: pattern))
    #expect(!CertificatePinner.matches("example.org", pattern: pattern))
    #expect(!CertificatePinner.matches("a.b.example.org", pattern: pattern))
    #expect(!CertificatePinner.matches("mediator.example.org.evil.example", pattern: pattern))
    #expect(!CertificatePinner.matches("mediatorexample.org", pattern: pattern))
    // OkHttp takes an empty label too
    #expect(CertificatePinner.matches(".example.org", pattern: pattern))
  }

  @Test("a **. pattern matches any number of labels in front of its domain, none included")
  func doubleWildcard() {
    let pattern = "**.example.com"
    #expect(CertificatePinner.matches("example.com", pattern: pattern))
    #expect(CertificatePinner.matches("a.example.com", pattern: pattern))
    #expect(CertificatePinner.matches("a.b.example.com", pattern: pattern))
    #expect(!CertificatePinner.matches("badexample.com", pattern: pattern))
    #expect(!CertificatePinner.matches("example.com.evil", pattern: pattern))
  }

  @Test("a host is matched in lower case, and a pattern is kept in lower case")
  func caseInsensitive() throws {
    let pinner = try CertificatePinner().adding("*.Example.ORG", pins: [Self.pin])

    #expect(pinner.pins.map(\.pattern) == ["*.example.org"])
    #expect(pinner.findMatchingPins("MEDIATOR.example.ORG").count == 1)
  }

  @Test("a pin is sha256/ and 32 bytes of base64 on a pattern with a leading *. or **. at most")
  func pinSyntax() throws {
    let pinner = CertificatePinner()
    #expect(throws: CertificatePinner.PinError.unexpectedPattern) {
      try pinner.adding("a*.example.com", pins: [Self.pin])
    }
    #expect(throws: CertificatePinner.PinError.unexpectedPattern) {
      try pinner.adding("*.*.example.com", pins: [Self.pin])
    }
    #expect(throws: CertificatePinner.PinError.unexpectedPattern) {
      try pinner.adding("", pins: [Self.pin])
    }
    #expect(throws: CertificatePinner.PinError.unsupportedHashAlgorithm) {
      try pinner.adding("example.com", pins: ["sha1/AAAAAAAAAAAAAAAAAAAAAAAAAAA="])
    }
    #expect(throws: CertificatePinner.PinError.invalidHash) {
      try pinner.adding("example.com", pins: ["sha256/not base64"])
    }
    #expect(throws: CertificatePinner.PinError.invalidHash) {
      try pinner.adding(
        "example.com", pins: ["sha256/" + Data(repeating: 1, count: 31).base64EncodedString()])
    }

    let added = try pinner.adding("**.example.com", pins: [Self.pin, Self.otherPin])
    #expect(added.pins.map(\.description) == [Self.pin, Self.otherPin])
    #expect(added.pins.first?.hash == Data(repeating: 1, count: 32))
  }

  @Test("a chain passes for a pinned host when one of its keys is pinned, and always for another")
  func chainCheck() throws {
    let pinner = try CertificatePinner().adding("example.com", pins: [Self.pin])
    let pinned = Data(repeating: 1, count: 32)
    let other = Data(repeating: 9, count: 32)

    #expect(pinner.accepts("example.com", chainSPKIHashes: [other, pinned]))
    #expect(!pinner.accepts("example.com", chainSPKIHashes: [other]))
    #expect(!pinner.accepts("example.com", chainSPKIHashes: []))
    #expect(pinner.accepts("unpinned.example.org", chainSPKIHashes: []))
  }

  @Test("the app's pinner pins the mediator with the four ISRG roots, and no other host")
  func appPinner() throws {
    let sink = RecordingLogSink()
    let pinner = CertificatePinner.app(
      now: try Self.date("2026-11-02T00:00:00Z"), log: sink.log(.network))

    let mediator = pinner.findMatchingPins("mediator.nyxchat.co")
    #expect(mediator.map(\.description) == CertificatePins.mediatorConfig.pins.map(\.pin))
    #expect(mediator.count == 4)
    #expect(pinner.findMatchingPins("storage.googleapis.com").isEmpty)
    #expect(pinner.findMatchingPins("www.googleapis.com").isEmpty)
    // Neither a subdomain of the mediator nor a retired host is pinned
    #expect(pinner.findMatchingPins("a.mediator.nyxchat.co").isEmpty)
    #expect(pinner.findMatchingPins("navia-abc.example.net").isEmpty)
    #expect(sink.entries.isEmpty)
  }

  @Test("the app's pinner leaves out a host with no pin valid now, and says so")
  func appPinnerExpired() throws {
    let sink = RecordingLogSink()
    // After the Gen-Y roots (2045-09-02), the last of the mediator's pins
    let pinner = CertificatePinner.app(
      now: try Self.date("2046-01-01T00:00:00Z"), log: sink.log(.network))

    #expect(pinner.pins.isEmpty)
    #expect(
      sink.entries == [
        .init(
          level: .warning, category: "SECURITY_network",
          message: "Certificate pinning disabled for mediator.nyxchat.co: empty valid pin set"),
        .init(
          level: .warning, category: "SECURITY_network",
          message: "Certificate pinning disabled for pay.nyxchat.co: empty valid pin set"),
      ])
  }

  @Test("the app's pinner warns of pins expiring within 30 days, and drops expired ones")
  func appPinnerExpiring() throws {
    let sink = RecordingLogSink()
    let calm = CertificatePinner.app(
      now: try Self.date("2026-11-02T00:00:00Z"), log: sink.log(.network))

    #expect(calm.findMatchingPins("mediator.nyxchat.co").count == 4)
    #expect(sink.messages.isEmpty)

    // ISRG Root X1 runs to 2035-06-04, which the mediator's pins warn of
    let mediatorSink = RecordingLogSink()
    let mediator = CertificatePinner.app(
      now: try Self.date("2035-05-20T00:00:00Z"), log: mediatorSink.log(.network))
    #expect(mediator.findMatchingPins("mediator.nyxchat.co").count == 4)
    #expect(
      mediatorSink.messages.contains("Certificate pins for mediator.nyxchat.co are expiring soon"))

    // Past Root X1, the other three are left
    let afterX1 = CertificatePinner.app(
      now: try Self.date("2035-07-01T00:00:00Z"), log: RecordingLogSink().log(.network))
    #expect(
      afterX1.findMatchingPins("mediator.nyxchat.co").map(\.description)
        == CertificatePins.mediatorConfig.pins.dropFirst().map(\.pin))
  }
}
