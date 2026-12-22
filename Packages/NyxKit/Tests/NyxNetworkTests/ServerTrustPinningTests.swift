import Foundation
import NyxTestSupport
import Security
import Testing

@testable import NyxNetwork

/// `ServerTrustPinning`: the system's own chain and hostname checks first, then the host's pins,
/// on a real `SecTrust` of the test leaf, anchored on itself and evaluated as of 2026-06-01.
@Suite
struct ServerTrustPinningTests {
  private static func date(_ text: String) throws -> Date {
    try #require(ISO8601DateFormatter().date(from: text))
  }

  /// The server trust of a connection to `host` that presented the test leaf.
  private func trust(
    host: String = CertificateFixtures.leafHost,
    anchored: Bool = true,
    at date: String = "2026-06-01T00:00:00Z"
  ) throws -> SecTrust {
    let leaf = try #require(CertificateFixtures.certificate(CertificateFixtures.leafDER))
    var trust: SecTrust?
    let created = SecTrustCreateWithCertificates(
      [leaf] as CFArray, SecPolicyCreateSSL(true, host as CFString), &trust)
    try #require(created == errSecSuccess)
    let made = try #require(trust)
    if anchored {
      SecTrustSetAnchorCertificates(made, [leaf] as CFArray)
      SecTrustSetAnchorCertificatesOnly(made, true)
    }
    SecTrustSetVerifyDate(made, try Self.date(date) as CFDate)
    return made
  }

  private func pinning(
    _ pattern: String,
    _ pins: [String],
    sink: RecordingLogSink = RecordingLogSink()
  ) throws -> ServerTrustPinning {
    ServerTrustPinning(
      pinner: try CertificatePinner().adding(pattern, pins: pins), log: sink.log(.network))
  }

  @Test("a trusted chain with a pinned key goes on to the system's handling")
  func pinnedKey() throws {
    let pinning = try pinning(CertificateFixtures.leafHost, [CertificateFixtures.leafPin])

    #expect(
      pinning.decide(host: CertificateFixtures.leafHost, trust: try trust()) == .defaultHandling)
  }

  @Test("a trusted chain with no pinned key is refused, with a security line naming the host")
  func noPinnedKey() throws {
    let sink = RecordingLogSink()
    let pinning = try pinning(
      CertificateFixtures.leafHost, CertificateFixtures.gtsRootPins, sink: sink)

    #expect(pinning.decide(host: CertificateFixtures.leafHost, trust: try trust()) == .reject)
    #expect(
      sink.entries == [
        .init(
          level: .warning, category: "SECURITY_network",
          message: "Certificate pinning failure for pinned.nyx.test: no pinned key in the chain")
      ])
  }

  @Test("a pinned host keeps the system's hostname check, so a pinned key on the wrong host fails")
  func hostnameChecked() throws {
    let pinning = try pinning("**.nyx.test", [CertificateFixtures.leafPin])

    #expect(
      pinning.decide(host: "other.nyx.test", trust: try trust(host: "other.nyx.test")) == .reject)
  }

  @Test("a pinned host keeps the system's chain checks: an untrusted or expired chain fails")
  func chainChecked() throws {
    let pinning = try pinning(CertificateFixtures.leafHost, [CertificateFixtures.leafPin])

    #expect(
      pinning.decide(host: CertificateFixtures.leafHost, trust: try trust(anchored: false))
        == .reject)
    #expect(
      pinning.decide(
        host: CertificateFixtures.leafHost, trust: try trust(at: "2027-06-01T00:00:00Z"))
        == .reject)
  }

  @Test("a host no pin names is left to the system, whatever its chain")
  func unpinnedHost() throws {
    let pinning = try pinning("storage.googleapis.com", CertificateFixtures.gtsRootPins)

    #expect(
      pinning.decide(host: CertificateFixtures.leafHost, trust: try trust(anchored: false))
        == .defaultHandling)
  }

  @Test("the app's check holds the app's pins")
  func appPins() {
    let pinning = ServerTrustPinning()

    #expect(!pinning.pinner.findMatchingPins("mediator.nyxchat.co").isEmpty)
    #expect(pinning.pinner.findMatchingPins("storage.googleapis.com").isEmpty)
  }
}
