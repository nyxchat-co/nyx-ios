import Foundation
@preconcurrency import Navia
import NyxDomain
import NyxFixtures
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxNavia

/// The known-answer file of the closing of a DID (`closing_kat.json`, the file navia's own tests
/// replay), through `NaviaManager` over the real bindings.
@Suite(.serialized, .timeLimit(.minutes(2)))
struct ClosingVectorsTests {
  private struct Blob: Decodable {
    let blobB64url: String

    enum CodingKeys: String, CodingKey {
      case blobB64url = "blob_b64url"
    }
  }

  private struct Closed: Decodable { let did: String }

  private struct Vectors: Decodable {
    let did: Closed
    let closing: Blob
    let refused: [Blob]
  }

  private let folder = TemporaryFolder("NyxNaviaClosingTests")

  private func manager() async throws -> NaviaManager {
    let manager = NaviaManager(
      keyGate: KeyGate.opened(.testKeys(naviaSeed: [UInt8](repeating: 9, count: 32))),
      mediatorOrigin: MediatorOriginConfig(origin: nil),
      storage: NaviaStorage(directory: folder.url))
    try await manager.initialize()
    return manager
  }

  @Test("the vector verifies for its DID, and none of the refused blobs closes anything")
  func vector() async throws {
    let vectors = try JSONDecoder().decode(
      Vectors.self, from: Fixtures.data("closing_kat.json"))
    let manager = try await manager()

    let closing = try #require(Base64Url.decode(vectors.closing.blobB64url))
    #expect(try await manager.verifyDidClosingIfOpen(blob: closing) == vectors.did.did)

    #expect(!vectors.refused.isEmpty)
    for refused in vectors.refused {
      let blob = try #require(Base64Url.decode(refused.blobB64url))
      await #expect(throws: (any Error).self) {
        try await manager.verifyDidClosingIfOpen(blob: blob)
      }
    }
    await manager.close()
  }

  @Test("a DID of ours signs a closing that verifies for it")
  func ownDid() async throws {
    let manager = try await manager()
    let did = try await manager.generateDid(
      uri: "https://mediator.nyx.test", routingKeys: [])

    let closing = try await manager.signDidClosingIfOpen(did: did)

    #expect(try await manager.verifyDidClosingIfOpen(blob: closing) == did)
    await manager.close()
  }
}
