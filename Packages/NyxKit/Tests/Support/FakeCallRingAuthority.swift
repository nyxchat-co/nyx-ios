import Foundation
import NyxNetwork

/// A `CallRingAuthority` over fixed answers: the token that rings `peerDid` is `token`, the
/// verifier of the token that rings `ownDid` is `verifier`. A nil answer is a closed Navia.
public final class FakeCallRingAuthority: CallRingAuthority {
  public static let token = Data(repeating: 0x5A, count: 32)
  public static let verifier = Data(repeating: 0xA5, count: 32)

  private let token: Data?
  private let verifier: Data?

  public init(
    token: Data? = FakeCallRingAuthority.token, verifier: Data? = FakeCallRingAuthority.verifier
  ) {
    self.token = token
    self.verifier = verifier
  }

  public func ringToken(ownDid: String, peerDid: String) async throws -> Data? { token }

  public func ringVerifier(ownDid: String, peerDid: String) async throws -> Data? { verifier }
}
