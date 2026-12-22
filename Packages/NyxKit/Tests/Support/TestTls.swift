import CommonCrypto
import CryptoKit
import Foundation
import NyxNetwork
import Security

/// A TLS identity for `127.0.0.1` and `localhost`, made fresh for each test run: nyx-android's
/// `TestTls`. A P-256 key and a self-signed certificate whose subject alternative names are
/// `localhost` and `127.0.0.1`, for TLS server authentication, valid from yesterday to tomorrow.
/// Nothing is read from or written to disk or the Keychain, so no key lives in the repository.
///
/// The certificate is written as DER by hand, as Android's is: a version 3 TBSCertificate signed
/// with ECDSA over SHA-256. The system makes a `SecIdentity` only from a PKCS #12 file
/// (`SecPKCS12Import`, which on iOS keeps it in memory), so the key and the certificate are written
/// into one too: the key in a shrouded key bag under PBE with SHA-1 and three-key Triple DES, the
/// certificate in a certificate bag, both named by one local key id, and the whole under an
/// HMAC-SHA-1 whose key comes from RFC 7292's key derivation, as `openssl pkcs12 -legacy` writes
/// one.
///
/// Its values are immutable once made, and the Security objects are safe to read from any thread.
public final class TestTls: @unchecked Sendable {
  /// The self-signed certificate.
  public let certificate: SecCertificate

  /// The key and the certificate, for the server side.
  public let identity: SecIdentity

  /// The certificate's pin as OkHttp writes it, `sha256/<base64 of the SPKI hash>`.
  public let pin: String

  private init(certificate: SecCertificate, identity: SecIdentity, pin: String) {
    self.certificate = certificate
    self.identity = identity
    self.pin = pin
  }

  /// A fresh identity for `127.0.0.1` and `localhost`, valid from yesterday to tomorrow.
  public static func localhost() throws -> TestTls {
    let key = P256.Signing.PrivateKey()
    let der = try certificateDER(key: key, now: Date())
    guard let certificate = SecCertificateCreateWithData(nil, Data(der) as CFData) else {
      throw TestTlsError("The test certificate does not read")
    }
    let identity = try importIdentity(pkcs12(key: key, certificate: der))
    guard let pin = SubjectPublicKeyInfo.pin(of: certificate) else {
      throw TestTlsError("The test certificate has no readable key")
    }
    return TestTls(certificate: certificate, identity: identity, pin: pin)
  }

  /// A session built from `configuration` that trusts a chain only when it ends at this
  /// certificate, in place of the system's roots, with the system's hostname check kept: for a
  /// client under test that takes its `URLSession` as it is, as Android's tests hand such a client
  /// an `OkHttpClient` with the test `sslSocketFactory`.
  public func trustingSession(
    configuration: URLSessionConfiguration, followsRedirects: Bool = true
  ) -> URLSession {
    URLSession(
      configuration: configuration,
      delegate: AnchoredTrustDelegate(anchor: certificate, followsRedirects: followsRedirects),
      delegateQueue: nil)
  }

  // MARK: - The certificate

  private static let oidECDSAWithSHA256: [UInt8] = [0x2A, 0x86, 0x48, 0xCE, 0x3D, 0x04, 0x03, 0x02]
  private static let oidCommonName: [UInt8] = [0x55, 0x04, 0x03]
  private static let oidSubjectAltName: [UInt8] = [0x55, 0x1D, 0x11]
  private static let oidExtKeyUsage: [UInt8] = [0x55, 0x1D, 0x25]
  private static let oidServerAuth: [UInt8] = [0x2B, 0x06, 0x01, 0x05, 0x05, 0x07, 0x03, 0x01]
  private static let day: TimeInterval = 86_400

  private static func certificateDER(key: P256.Signing.PrivateKey, now: Date) throws -> [UInt8] {
    let name = DER.sequence(
      DER.set(DER.sequence(DER.oid(oidCommonName), DER.utf8("localhost"))))
    let algorithm = DER.sequence(DER.oid(oidECDSAWithSHA256))
    let altNames = DER.sequence(
      DER.tagged(0x82, Array("localhost".utf8)), DER.tagged(0x87, [127, 0, 0, 1]))
    let extensions = DER.explicit(
      3,
      DER.sequence(
        DER.sequence(DER.oid(oidSubjectAltName), DER.octets(altNames)),
        DER.sequence(DER.oid(oidExtKeyUsage), DER.octets(DER.sequence(DER.oid(oidServerAuth))))
      ))
    var serial = (0..<8).map { _ in UInt8.random(in: 0...255) }
    serial[0] = serial[0] & 0x3F | 0x40
    let tbs = DER.sequence(
      DER.explicit(0, DER.integer([2])),
      DER.integer(serial),
      algorithm,
      name,
      DER.sequence(DER.utcTime(now - day), DER.utcTime(now + day)),
      name,
      Array(key.publicKey.derRepresentation),
      extensions
    )
    let signature = try key.signature(for: Data(tbs)).derRepresentation
    return DER.sequence(tbs, algorithm, DER.tagged(0x03, [0] + Array(signature)))
  }

  // MARK: - PKCS #12

  private static let password = "test"
  private static let iterations = 2_048
  private static let oidData: [UInt8] = [0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x07, 0x01]
  private static let oidShroudedKeyBag: [UInt8] = [
    0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x0C, 0x0A, 0x01, 0x02,
  ]
  private static let oidCertBag: [UInt8] = [
    0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x0C, 0x0A, 0x01, 0x03,
  ]
  private static let oidX509Certificate: [UInt8] = [
    0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x09, 0x16, 0x01,
  ]
  private static let oidLocalKeyID: [UInt8] = [
    0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x09, 0x15,
  ]
  private static let oidPBEWithSHAAnd3KeyTripleDES: [UInt8] = [
    0x2A, 0x86, 0x48, 0x86, 0xF7, 0x0D, 0x01, 0x0C, 0x01, 0x03,
  ]
  private static let oidSHA1: [UInt8] = [0x2B, 0x0E, 0x03, 0x02, 0x1A]

  private static func pkcs12(key: P256.Signing.PrivateKey, certificate: [UInt8]) throws -> [UInt8] {
    let secret = bmpString(password)
    let localKeyID = DER.sequence(
      DER.oid(oidLocalKeyID), DER.set(DER.octets(Array(Insecure.SHA1.hash(data: certificate)))))

    let keySalt = (0..<8).map { _ in UInt8.random(in: 0...255) }
    let encryptedKey = try tripleDES(
      Array(key.derRepresentation),
      key: derivedKey(id: 1, password: secret, salt: keySalt, length: 24),
      iv: derivedKey(id: 2, password: secret, salt: keySalt, length: 8))
    let shroudedKey = DER.sequence(
      DER.sequence(
        DER.oid(oidPBEWithSHAAnd3KeyTripleDES),
        DER.sequence(DER.octets(keySalt), DER.integer(integerBytes(iterations)))),
      DER.octets(encryptedKey))
    let keyBags = DER.sequence(
      DER.sequence(DER.oid(oidShroudedKeyBag), DER.explicit(0, shroudedKey), DER.set(localKeyID)))
    let certBags = DER.sequence(
      DER.sequence(
        DER.oid(oidCertBag),
        DER.explicit(
          0, DER.sequence(DER.oid(oidX509Certificate), DER.explicit(0, DER.octets(certificate)))),
        DER.set(localKeyID)))
    let authenticatedSafe = DER.sequence(
      DER.sequence(DER.oid(oidData), DER.explicit(0, DER.octets(keyBags))),
      DER.sequence(DER.oid(oidData), DER.explicit(0, DER.octets(certBags))))

    let macSalt = (0..<8).map { _ in UInt8.random(in: 0...255) }
    let macKey = derivedKey(id: 3, password: secret, salt: macSalt, length: 20)
    let mac = HMAC<Insecure.SHA1>.authenticationCode(
      for: Data(authenticatedSafe), using: SymmetricKey(data: macKey))
    return DER.sequence(
      DER.integer([3]),
      DER.sequence(DER.oid(oidData), DER.explicit(0, DER.octets(authenticatedSafe))),
      DER.sequence(
        DER.sequence(DER.sequence(DER.oid(oidSHA1), DER.null), DER.octets(Array(mac))),
        DER.octets(macSalt),
        DER.integer(integerBytes(iterations))))
  }

  private static func importIdentity(_ pkcs12: [UInt8]) throws -> SecIdentity {
    var items: CFArray?
    let options = [kSecImportExportPassphrase as String: password] as CFDictionary
    let status = SecPKCS12Import(Data(pkcs12) as CFData, options, &items)
    guard status == errSecSuccess,
      let first = (items as? [[String: Any]])?.first,
      let value = first[kSecImportItemIdentity as String] as CFTypeRef?,
      CFGetTypeID(value) == SecIdentityGetTypeID()
    else { throw TestTlsError("SecPKCS12Import refused the test identity (\(status))") }
    return unsafeDowncast(value, to: SecIdentity.self)
  }

  /// `text` as a PKCS #12 password: UTF-16 big-endian with a terminating zero.
  private static func bmpString(_ text: String) -> [UInt8] {
    text.utf16.flatMap { [UInt8($0 >> 8), UInt8($0 & 0xFF)] } + [0, 0]
  }

  /// RFC 7292 appendix B.2 over SHA-1: `length` bytes of key material of purpose `id` (1 a key,
  /// 2 an IV, 3 a MAC key).
  private static func derivedKey(id: UInt8, password: [UInt8], salt: [UInt8], length: Int)
    -> [UInt8]
  {
    let u = 20
    let v = 64
    func filled(_ bytes: [UInt8]) -> [UInt8] {
      guard !bytes.isEmpty else { return [] }
      let count = v * ((bytes.count + v - 1) / v)
      return (0..<count).map { bytes[$0 % bytes.count] }
    }
    let diversifier = [UInt8](repeating: id, count: v)
    var input = filled(salt) + filled(password)
    var output: [UInt8] = []
    while true {
      var block = Array(Insecure.SHA1.hash(data: diversifier + input))
      for _ in 1..<iterations { block = Array(Insecure.SHA1.hash(data: block)) }
      output += block
      if output.count >= length { return Array(output.prefix(length)) }
      let b = (0..<v).map { block[$0 % u] }
      for start in stride(from: 0, to: input.count, by: v) {
        var carry = 1
        for index in (0..<v).reversed() {
          let sum = Int(input[start + index]) + Int(b[index]) + carry
          input[start + index] = UInt8(sum & 0xFF)
          carry = sum >> 8
        }
      }
    }
  }

  private static func tripleDES(_ plaintext: [UInt8], key: [UInt8], iv: [UInt8]) throws -> [UInt8] {
    var output = [UInt8](repeating: 0, count: plaintext.count + kCCBlockSize3DES)
    var written = 0
    let status = CCCrypt(
      CCOperation(kCCEncrypt), CCAlgorithm(kCCAlgorithm3DES), CCOptions(kCCOptionPKCS7Padding),
      key, key.count, iv, plaintext, plaintext.count, &output, output.count, &written)
    guard status == kCCSuccess else { throw TestTlsError("Triple DES failed (\(status))") }
    return Array(output.prefix(written))
  }

  /// `value` as the content bytes of a DER INTEGER.
  private static func integerBytes(_ value: Int) -> [UInt8] {
    var bytes: [UInt8] = []
    var rest = value
    repeat {
      bytes.insert(UInt8(rest & 0xFF), at: 0)
      rest >>= 8
    } while rest > 0
    if bytes[0] & 0x80 != 0 { bytes.insert(0, at: 0) }
    return bytes
  }
}

/// The delegate of `TestTls.trustingSession(configuration:)`: a server trust is accepted when it
/// evaluates with `anchor` as its only anchor, and the challenge is cancelled otherwise. It answers
/// the challenge at the session's level and at the task's, whichever the system asks.
final class AnchoredTrustDelegate: NSObject, URLSessionTaskDelegate, @unchecked Sendable {
  private let anchor: SecCertificate
  private let followsRedirects: Bool

  init(anchor: SecCertificate, followsRedirects: Bool) {
    self.anchor = anchor
    self.followsRedirects = followsRedirects
  }

  func urlSession(
    _ session: URLSession, task: URLSessionTask,
    willPerformHTTPRedirection response: HTTPURLResponse, newRequest request: URLRequest,
    completionHandler: @escaping @Sendable (URLRequest?) -> Void
  ) {
    completionHandler(followsRedirects ? request : nil)
  }

  func urlSession(
    _ session: URLSession, didReceive challenge: URLAuthenticationChallenge,
    completionHandler:
      @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
  ) {
    answer(challenge, completionHandler)
  }

  func urlSession(
    _ session: URLSession, task: URLSessionTask, didReceive challenge: URLAuthenticationChallenge,
    completionHandler:
      @escaping @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
  ) {
    answer(challenge, completionHandler)
  }

  private func answer(
    _ challenge: URLAuthenticationChallenge,
    _ completionHandler: @Sendable (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
  ) {
    let space = challenge.protectionSpace
    guard space.authenticationMethod == NSURLAuthenticationMethodServerTrust,
      let trust = space.serverTrust
    else {
      completionHandler(.performDefaultHandling, nil)
      return
    }
    SecTrustSetAnchorCertificates(trust, [anchor] as CFArray)
    SecTrustSetAnchorCertificatesOnly(trust, true)
    if SecTrustEvaluateWithError(trust, nil) {
      completionHandler(.useCredential, URLCredential(trust: trust))
    } else {
      completionHandler(.cancelAuthenticationChallenge, nil)
    }
  }
}

/// Why `TestTls` could not make its identity.
public struct TestTlsError: Error, CustomStringConvertible {
  public let description: String

  public init(_ description: String) {
    self.description = description
  }
}

/// The DER the test identity is written with: nyx-android's `TestTls` helpers.
private enum DER {
  static let null: [UInt8] = [0x05, 0x00]

  static func tagged(_ tag: UInt8, _ content: [UInt8]) -> [UInt8] {
    var length: [UInt8] = []
    if content.count < 0x80 {
      length = [UInt8(content.count)]
    } else {
      var rest = content.count
      while rest > 0 {
        length.insert(UInt8(rest & 0xFF), at: 0)
        rest >>= 8
      }
      length.insert(0x80 | UInt8(length.count), at: 0)
    }
    return [tag] + length + content
  }

  static func sequence(_ parts: [UInt8]...) -> [UInt8] { tagged(0x30, parts.flatMap { $0 }) }

  static func set(_ parts: [UInt8]...) -> [UInt8] { tagged(0x31, parts.flatMap { $0 }) }

  static func explicit(_ number: UInt8, _ content: [UInt8]) -> [UInt8] {
    tagged(0xA0 | number, content)
  }

  static func integer(_ bytes: [UInt8]) -> [UInt8] { tagged(0x02, bytes) }

  static func oid(_ encoded: [UInt8]) -> [UInt8] { tagged(0x06, encoded) }

  static func octets(_ bytes: [UInt8]) -> [UInt8] { tagged(0x04, bytes) }

  static func utf8(_ text: String) -> [UInt8] { tagged(0x0C, Array(text.utf8)) }

  static func utcTime(_ date: Date) -> [UInt8] {
    let format = DateFormatter()
    format.locale = Locale(identifier: "en_US_POSIX")
    format.timeZone = TimeZone(identifier: "UTC")
    format.dateFormat = "yyMMddHHmmss'Z'"
    return tagged(0x17, Array(format.string(from: date).utf8))
  }
}
