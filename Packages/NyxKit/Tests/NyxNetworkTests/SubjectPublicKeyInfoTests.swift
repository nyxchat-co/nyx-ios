import Foundation
import Testing

@testable import NyxNetwork

/// `SubjectPublicKeyInfo`: the bytes OkHttp hashes for a pin, read out of the certificate's DER,
/// against the pins Google publishes for its roots.
@Suite
struct SubjectPublicKeyInfoTests {
  @Test("the pin of each GTS root is the one Google publishes for it")
  func gtsRoots() throws {
    let roots = [
      CertificateFixtures.gtsRootR1DER, CertificateFixtures.gtsRootR2DER,
      CertificateFixtures.gtsRootR3DER, CertificateFixtures.gtsRootR4DER,
    ]
    let pins = try roots.map { der in
      SubjectPublicKeyInfo.pin(of: try #require(CertificateFixtures.certificate(der)))
    }

    #expect(pins == CertificateFixtures.gtsRootPins)
  }

  @Test("the pin of an EC leaf is the SHA-256 of its SubjectPublicKeyInfo")
  func leaf() throws {
    let leaf = try #require(CertificateFixtures.certificate(CertificateFixtures.leafDER))

    #expect(SubjectPublicKeyInfo.pin(of: leaf) == CertificateFixtures.leafPin)
    // An EC P-256 key's SubjectPublicKeyInfo: a SEQUENCE of 89 bytes
    let spki = try #require(SubjectPublicKeyInfo.der(of: leaf))
    #expect(spki.count == 91)
    #expect(spki.first == 0x30)
  }

  @Test("a truncated certificate, or one with bytes after it, reads as nil")
  func malformed() {
    let der = CertificateFixtures.leafDER
    for length in 0..<der.count {
      #expect(SubjectPublicKeyInfo.der(ofCertificateDER: der.prefix(length)) == nil, "\(length)")
    }
    #expect(SubjectPublicKeyInfo.der(ofCertificateDER: der + Data([0])) == nil)
  }

  @Test("a certificate whose fields are not what X.509 puts there reads as nil")
  func wrongStructure() {
    // An indefinite length, which DER does not allow
    #expect(SubjectPublicKeyInfo.der(ofCertificateDER: Data([0x30, 0x80, 0x00, 0x00])) == nil)
    // A length of five bytes
    #expect(
      SubjectPublicKeyInfo.der(ofCertificateDER: Data([0x30, 0x85, 0, 0, 0, 0, 1, 0])) == nil)
    // A SEQUENCE holding a SEQUENCE holding an INTEGER and nothing else
    #expect(
      SubjectPublicKeyInfo.der(ofCertificateDER: Data([0x30, 0x05, 0x30, 0x03, 0x02, 0x01, 0x01]))
        == nil)
    // Not a SEQUENCE at all
    var der = CertificateFixtures.leafDER
    der[0] = 0x31
    #expect(SubjectPublicKeyInfo.der(ofCertificateDER: der) == nil)
  }
}
