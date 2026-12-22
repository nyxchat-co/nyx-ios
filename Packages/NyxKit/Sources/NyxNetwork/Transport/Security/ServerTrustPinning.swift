import Foundation
import NyxFoundation
import Security

/// The server trust check of every TLS connection the pinned session makes: the delegate side of
/// OkHttp's `CertificatePinner`, as `PinningDelegate` runs it for each server trust challenge.
///
/// - A host no pin names is left to the system: default handling, which evaluates the chain
///   against the trust store and the ATS pins of `App/Info.plist`.
/// - A pinned host's trust is evaluated first, with the SSL policy for that host which the system
///   put on it, so the system's chain and hostname checks run as they always do. A chain that
///   fails them is refused.
/// - The chain the system built and trusted, leaf to anchor, is then checked against the host's
///   pins (`CertificatePinner.accepts(_:chainSPKIHashes:)`). A chain with no pinned key is
///   refused, which fails the connection as OkHttp's `SSLPeerUnverifiedException` does, and a
///   security line names the host. A chain with one goes on to default handling, so ATS checks
///   it again.
public struct ServerTrustPinning: Sendable {
  /// What a challenge gets.
  public enum Decision: Sendable, Equatable {
    /// The system's own evaluation: `URLSession.AuthChallengeDisposition.performDefaultHandling`.
    case defaultHandling
    /// The connection fails: `cancelAuthenticationChallenge`.
    case reject
  }

  /// The pins the session holds.
  public let pinner: CertificatePinner

  private let log: NyxLog

  /// The check of the app's pins (`CertificatePinner.app()`), built at `now`.
  public init(now: Date = Date()) {
    self.init(pinner: .app(now: now))
  }

  /// The check of `pinner`'s pins, logging to `log`: the blob client's own session checks the
  /// blob hosts' pins with it.
  public init(pinner: CertificatePinner, log: NyxLog = NyxLog(.network)) {
    self.pinner = pinner
    self.log = log
  }

  /// The decision for `trust`, the server trust of a TLS connection to `host`.
  public func decide(host: String, trust: SecTrust) -> Decision {
    if pinner.findMatchingPins(host).isEmpty { return .defaultHandling }
    var error: CFError?
    guard SecTrustEvaluateWithError(trust, &error) else {
      let code = error.map { CFErrorGetCode($0) } ?? 0
      log.warning("TLS chain of pinned host \(host) not trusted (\(code))")
      return .reject
    }
    let chain = (SecTrustCopyCertificateChain(trust) as? [SecCertificate]) ?? []
    let hashes = chain.compactMap(SubjectPublicKeyInfo.sha256(of:))
    guard pinner.accepts(host, chainSPKIHashes: hashes) else {
      log.security("Certificate pinning failure for \(host): no pinned key in the chain")
      return .reject
    }
    return .defaultHandling
  }
}
