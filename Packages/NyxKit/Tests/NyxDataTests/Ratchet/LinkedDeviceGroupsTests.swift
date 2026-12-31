import Foundation
import NyxDomain
import NyxFoundation
import NyxLogicTestSupport
import NyxNavia
import Testing

@testable import NyxData
@testable import NyxPersistence

/// What a linked device cannot do in a group, because the group's DID is its root's and the root's
/// sessions are on the main device: an invite it made itself would be answered where nothing can open
/// the answer, so the main device sends it, and in a group call it would hear nobody and be heard by
/// nobody, so it is in none.
@Suite(.timeLimit(.minutes(2)))
struct LinkedDeviceGroupsTests {
  private static let root = "did:peer:2.EzRoot"
  private static let linkedDid = "did:peer:2.EzLinked"

  private let member: RatchetPeer
  private let main: RatchetPeer
  private let linked: RatchetPeer

  init() throws {
    let clock = ManualClock(wallMillis: 1_800_000_000_000)
    member = try RatchetPeer(did: "did:peer:2.EzMember", clock: clock, seed: 1)
    main = try RatchetPeer(did: Self.root, clock: clock, seed: 2)
    linked = try RatchetPeer(did: Self.root, clock: clock, seed: 3)
  }

  @Test("the accept of an invite the main device sent for a linked one opens there")
  func acceptOpensOnTheMainDevice() async throws {
    let bundle = try await main.service.mintBundle(ourDid: Self.root)
    _ = try await member.service.startOutbound(
      ourDid: member.did, peerDid: Self.root, bundle: bundle)

    let accept = try await member.seal("accept", to: main)

    #expect(try await main.receive(accept, from: member).row != nil)
  }

  @Test(
    "the accept of an invite a linked device sent itself, as the first release does, is lost on the main device, with no ask"
  )
  func acceptIsLostOnTheMainDevice() async throws {
    // Given the invite names the root and carries a bundle from the linked device's own account
    let bundle = try await linked.service.mintBundle(ourDid: Self.root)
    _ = try await main.service.mintBundle(ourDid: Self.root)
    _ = try await member.service.startOutbound(
      ourDid: member.did, peerDid: Self.root, bundle: bundle)

    // When the invitee answers the root
    let accept = try await member.seal("accept", to: main)

    // Then the main device, whose queue the root is, drops it; only the sender could open it
    #expect(try await main.receive(accept, from: member).row == nil)
    #expect(main.initSender.all.isEmpty)
    #expect(try await linked.receive(accept, from: member).row != nil)
  }

  @Test("a linked device in a group call can neither give a key nor take one, even as itself")
  func callKeysNeverPass() async throws {
    // Given a member with a session to each device of the account, as the group's messages leave it
    try await pair(main, as: Self.root)
    try await pair(linked, as: Self.linkedDid)
    let key = Data("key".utf8)

    // The main device is the control
    let fromMain = try await main.service.encrypt(
      ourDid: Self.root, peerDid: member.did, plaintext: key)
    #expect(await opened(fromMain, at: member, as: member.did, from: Self.root) == key)

    // As the app runs today the linked device speaks as the root, and has no session of it
    await #expect(throws: RatchetNoSessionError.self) {
      try await linked.service.encrypt(ourDid: Self.root, peerDid: member.did, plaintext: key)
    }
    let toRoot = try await member.service.encrypt(
      ourDid: member.did, peerDid: Self.root, plaintext: key)
    #expect(await opened(toRoot, at: linked, as: Self.root, from: member.did) == nil)

    // Speaking as itself does not help: the member looks only in the root's session, and answers
    // in it
    let fromLinked = try await linked.service.encrypt(
      ourDid: Self.linkedDid, peerDid: member.did, plaintext: key)
    #expect(await opened(fromLinked, at: member, as: member.did, from: Self.root) == nil)
    #expect(await opened(toRoot, at: linked, as: Self.linkedDid, from: member.did) == nil)
    #expect(await opened(fromLinked, at: member, as: member.did, from: Self.linkedDid) == key)
  }

  private func pair(_ device: RatchetPeer, as did: String) async throws {
    let theirs = try await member.service.mintBundle(ourDid: member.did)
    let ours = try await device.service.mintBundle(ourDid: did)
    _ = try await device.service.startOutbound(ourDid: did, peerDid: member.did, bundle: theirs)
    _ = try await member.service.startOutbound(ourDid: member.did, peerDid: did, bundle: ours)
  }

  private func opened(
    _ ciphertext: Data, at device: RatchetPeer, as ourDid: String, from peerDid: String
  ) async -> Data? {
    await device.service.openLive(
      ourDid: ourDid, peerDid: peerDid, ciphertext: ciphertext, accept: { _ in true }, held: nil)
  }
}
