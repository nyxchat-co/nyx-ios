import Foundation
import NyxFoundation
import NyxNavia
import NyxNetwork
import NyxProtocol
import Testing

@testable import NyxData
@testable import NyxPersistence

/// The link pair of a linked device (navia's `docs/protocol.md`, 7.6): an `init` of the main
/// device with another identity key is "main device replaced".
@Suite(.timeLimit(.minutes(2)))
struct MainReplacedInitTests {
  let clock = ManualClock(wallMillis: 1_800_000_000_000)

  /// A linked device with a session to its main device over the link pair, and the pinned key.
  private func linkedDevice() async throws -> (device: RatchetPeer, main: RatchetPeer) {
    let device = try RatchetPeer(
      did: "did:peer:2.EzLinkOurs", clock: clock, seed: 2, verifier: FakeDeviceVerifier())
    let main = try RatchetPeer(did: "did:peer:2.EzLinkMain", clock: clock, seed: 1)
    device.directory.know(device.did, main.did)
    try await device.storage.deviceStore.putOwnDevice(
      OwnDeviceRecord(
        id: "m1", name: "phone", platform: "android", main: true, linkOurDid: device.did,
        linkPeerDid: main.did))
    _ = try await main.service.startOutbound(
      ourDid: main.did, peerDid: device.did,
      bundle: try await device.service.mintBundle(ourDid: device.did))
    _ = try await device.receive(try await main.seal("m-1", to: device), from: main)
    return (device, main)
  }

  private func replacedInit(_ main: RatchetPeer, to device: RatchetPeer) async throws
    -> JSONObject
  {
    let restored = try RatchetPeer(did: main.did, clock: clock, seed: 5)
    clock.advance(by: .seconds(60))
    let envelope = try #require(
      try await restored.service.buildInit(
        ourDid: main.did, peerDid: device.did, reason: .restored))
    return try #require(try JSONObject(parsing: envelope).optJSONObject("body"))
  }

  @Test("another identity key of the main device on the link pair blocks the pair")
  func newKeyBlocksThePair() async throws {
    let (device, main) = try await linkedDevice()
    let body = try await replacedInit(main, to: device)

    let outcome = try await device.service.acceptInit(
      ourDid: device.did, peerDid: main.did, createdTimeSeconds: clock.currentTimeMillis / 1_000,
      body: body)

    #expect(outcome == .acceptedNewKey)
    let store = device.storage.deviceStore
    #expect(try await store.isMainReplaced(ownDeviceId: "m1"))
    #expect(try await store.replacedMain()?.id == "m1")
  }

  @Test("the pinned identity key of the main device blocks nothing")
  func pinnedKeyBlocksNothing() async throws {
    let (device, main) = try await linkedDevice()
    clock.advance(by: .seconds(60))
    let envelope = try #require(
      try await main.service.buildInit(ourDid: main.did, peerDid: device.did, reason: .failed))
    let body = try #require(try JSONObject(parsing: envelope).optJSONObject("body"))

    _ = try await device.service.acceptInit(
      ourDid: device.did, peerDid: main.did, createdTimeSeconds: clock.currentTimeMillis / 1_000,
      body: body)

    #expect(try await !device.storage.deviceStore.isMainReplaced(ownDeviceId: "m1"))
  }
}
