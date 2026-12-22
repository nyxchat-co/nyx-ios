import Foundation
import NyxData
import NyxNetwork
import NyxPersistence

/// The ring token of a call (`CallRingAuthority`) on a device of an account that has several: the
/// main device derives `call_token(own root, callee)` itself, a linked device holds no root key and
/// uses the token the main device gave for that callee (`sync ring`). The verifier of a DID is
/// always derived here, from the DID's own key.
struct DeviceRingAuthority: CallRingAuthority {
  let navia: any CallRingAuthority
  let directory: @Sendable () -> DeviceDirectory
  let store: @Sendable () -> DeviceStore

  func ringToken(ownDid: String, peerDid: String) async throws -> Data? {
    if (try? await directory().isMain()) ?? true {
      return try await navia.ringToken(ownDid: ownDid, peerDid: peerDid)
    }
    return try await store().ringToken(callee: peerDid)
  }

  func ringVerifier(ownDid: String, peerDid: String) async throws -> Data? {
    try await navia.ringVerifier(ownDid: ownDid, peerDid: peerDid)
  }
}
