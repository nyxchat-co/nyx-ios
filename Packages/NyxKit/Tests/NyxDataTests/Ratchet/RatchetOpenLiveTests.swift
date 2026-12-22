import Foundation
import NyxCallProtocol
import NyxDomain
import NyxFoundation
import NyxLogicTestSupport
import Testing

@testable import NyxData
@testable import NyxPersistence

/// `RatchetService.openLive` over the real engine: the carrier is a group call's SFU, so it opens
/// what a known session or a pinned identity vouches for and changes nothing otherwise.
@Suite(.timeLimit(.minutes(2)))
struct RatchetOpenLiveTests {
  let clock = ManualClock(wallMillis: 1_800_000_000_000)

  private func peers() throws -> (alice: RatchetPeer, bob: RatchetPeer) {
    (
      try RatchetPeer(did: "did:peer:2.EzAlice", clock: clock, seed: 1),
      try RatchetPeer(did: "did:peer:2.EzBob", clock: clock, seed: 2)
    )
  }

  /// Alice's first frame to Bob is a pre-key message. With `pinned`, Bob holds Alice's identity key.
  private func preKeyMessage(pinned: Bool) async throws -> (
    alice: RatchetPeer, bob: RatchetPeer, ct: Data
  ) {
    let (alice, bob) = try peers()
    let bobBundle = try await bob.service.mintBundle(ourDid: bob.did)
    let aliceBundle = try await alice.service.mintBundle(ourDid: alice.did)
    if pinned {
      _ = try await bob.service.startOutbound(
        ourDid: bob.did, peerDid: alice.did, bundle: aliceBundle)
    }
    _ = try await alice.service.startOutbound(
      ourDid: alice.did, peerDid: bob.did, bundle: bobBundle)
    let ct = try await alice.seal("m-1", to: bob)
    #expect(bob.service.isPreKey(ct))
    return (alice, bob, ct)
  }

  @Test("a pre-key message from a pinned identity opens and makes the session")
  func pinnedPreKeyOpens() async throws {
    let (alice, bob, ct) = try await preKeyMessage(pinned: true)
    let plain = await bob.service.openLive(ourDid: bob.did, peerDid: alice.did, ciphertext: ct)
    #expect(plain != nil)
    #expect(try await bob.pendingIds().isEmpty)
    #expect(bob.initSender.all.isEmpty)
    #expect(try await bob.service.hasSession(ourDid: bob.did, peerDid: alice.did))
  }

  @Test("a pre-key message from an unpinned identity opens nothing and makes no session")
  func unpinnedPreKeyRefused() async throws {
    let (alice, bob, ct) = try await preKeyMessage(pinned: false)
    #expect(await bob.service.openLive(ourDid: bob.did, peerDid: alice.did, ciphertext: ct) == nil)
    #expect(try await bob.service.hasSession(ourDid: bob.did, peerDid: alice.did) == false)
    #expect(bob.initSender.all.isEmpty)
  }

  @Test("a pre-key message under another identity key than the pinned one opens nothing")
  func forgedPreKeyRefused() async throws {
    let (alice, bob) = try peers()
    let bobBundle = try await bob.service.mintBundle(ourDid: bob.did)
    let aliceBundle = try await alice.service.mintBundle(ourDid: alice.did)
    _ = try await bob.service.startOutbound(
      ourDid: bob.did, peerDid: alice.did, bundle: aliceBundle)
    let mallory = try RatchetPeer(did: "did:peer:2.EzMallory", clock: clock, seed: 9)
    _ = try await mallory.service.startOutbound(
      ourDid: mallory.did, peerDid: bob.did, bundle: bobBundle)
    let forged = try await mallory.seal("m-1", to: bob)

    #expect(
      await bob.service.openLive(ourDid: bob.did, peerDid: alice.did, ciphertext: forged) == nil)
    #expect(bob.initSender.all.isEmpty)
  }

  @Test("a key message in a pre-key message fits a data channel packet")
  func preKeyKeyMessageFits() async throws {
    let (alice, bob) = try peers()
    let bundle = try await bob.service.mintBundle(ourDid: bob.did)
    _ = try await alice.service.startOutbound(ourDid: alice.did, peerDid: bob.did, bundle: bundle)
    let message = GroupCallDataMessage.key(
      call: UUID().uuidString.lowercased(), pid: String(repeating: "f", count: 32), index: 254,
      key: Data(repeating: 0xFF, count: 32))

    let ct = try await alice.service.encrypt(
      ourDid: alice.did, peerDid: bob.did, plaintext: message.encoded())

    #expect(alice.service.isPreKey(ct))
    #expect(ct.count <= GroupCallPacket.maxBody)
  }

  @Test("garbage opens nothing and asks for no reset")
  func garbageRefused() async throws {
    let (alice, bob, _) = try await preKeyMessage(pinned: true)
    #expect(
      await bob.service.openLive(ourDid: bob.did, peerDid: alice.did, ciphertext: Data([1, 2, 3]))
        == nil)
    #expect(bob.initSender.all.isEmpty)
  }
}
