import CryptoKit
import Foundation
import Security

/// The SubjectPublicKeyInfo of an X.509 certificate, the bytes a pin hashes: OkHttp's
/// `CertificatePinner.sha256Hash`, which hashes `publicKey.encoded`, the key's X.509 encoding.
///
/// The bytes are read out of the certificate's own DER: `Certificate`, its `tbsCertificate`, and
/// the seventh field of that, after the optional `[0]` version, the serial number, the signature
/// algorithm, the issuer, the validity and the subject. Reading them rather than re-encoding the
/// key from `SecKey` covers every key type the same way. The walk is flat, with no recursion, and
/// checks every length against what is left, so a malformed certificate reads as nil.
public enum SubjectPublicKeyInfo {
  /// The DER of the SubjectPublicKeyInfo of `certificate`, or nil when its DER cannot be read.
  public static func der(of certificate: SecCertificate) -> Data? {
    der(ofCertificateDER: SecCertificateCopyData(certificate) as Data)
  }

  /// The SHA-256 of the SubjectPublicKeyInfo of `certificate`, or nil when its DER cannot be read.
  public static func sha256(of certificate: SecCertificate) -> Data? {
    der(of: certificate).map { Data(SHA256.hash(data: $0)) }
  }

  /// The pin of `certificate`, `sha256/` and the base64 SHA-256 of its SubjectPublicKeyInfo, as
  /// OkHttp's `CertificatePinner.pin` writes it.
  public static func pin(of certificate: SecCertificate) -> String? {
    sha256(of: certificate).map { "sha256/" + $0.base64EncodedString() }
  }

  /// The DER of the SubjectPublicKeyInfo in the certificate `der`.
  static func der(ofCertificateDER der: Data) -> Data? {
    let bytes = [UInt8](der)
    guard let certificate = element(in: bytes, at: 0), certificate.tag == sequence,
      certificate.end == bytes.count,
      let tbs = element(in: bytes, at: certificate.contentStart), tbs.tag == sequence
    else { return nil }

    var offset = tbs.contentStart
    guard var field = element(in: bytes, at: offset, limit: tbs.end) else { return nil }
    if field.tag == explicitVersion {
      offset = field.end
      guard let next = element(in: bytes, at: offset, limit: tbs.end) else { return nil }
      field = next
    }
    // serialNumber, signature, issuer, validity, subject
    let skipped: [UInt8] = [integer, sequence, sequence, sequence, sequence]
    for tag in skipped {
      guard field.tag == tag else { return nil }
      offset = field.end
      guard let next = element(in: bytes, at: offset, limit: tbs.end) else { return nil }
      field = next
    }
    guard field.tag == sequence else { return nil }
    return Data(bytes[field.start..<field.end])
  }

  /// One DER element: its tag, where it starts, where its content starts and where it ends.
  private struct Element {
    var tag: UInt8
    var start: Int
    var contentStart: Int
    var end: Int
  }

  /// The element that starts at `offset` and ends at or before `limit` (the end of `bytes` when
  /// nil), with a single-byte tag and a definite length of at most four bytes, or nil.
  private static func element(in bytes: [UInt8], at offset: Int, limit: Int? = nil) -> Element? {
    let limit = limit ?? bytes.count
    guard offset >= 0, offset + 2 <= limit else { return nil }
    let tag = bytes[offset]
    // A tag number of 31 continues in the next bytes, which no field read here uses
    guard tag & 0x1F != 0x1F else { return nil }
    let first = Int(bytes[offset + 1])
    var contentStart = offset + 2
    var length = 0
    if first < 0x80 {
      length = first
    } else {
      let count = first & 0x7F
      // 0x80 is the indefinite length, which DER does not allow
      guard (1...4).contains(count), contentStart + count <= limit else { return nil }
      for index in 0..<count {
        length = length << 8 | Int(bytes[contentStart + index])
      }
      contentStart += count
    }
    guard length <= limit - contentStart else { return nil }
    return Element(tag: tag, start: offset, contentStart: contentStart, end: contentStart + length)
  }

  private static let sequence: UInt8 = 0x30
  private static let integer: UInt8 = 0x02
  private static let explicitVersion: UInt8 = 0xA0
}
