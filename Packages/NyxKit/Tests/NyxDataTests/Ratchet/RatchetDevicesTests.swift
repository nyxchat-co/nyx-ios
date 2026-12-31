import Foundation
import NyxFoundation
import NyxNavia
import NyxNetwork
import NyxProtocol
import Testing
import os

@testable import NyxData
@testable import NyxPersistence

/// The ratchet service with device lists (navia's `docs/protocol.md`, 7.6): a list that comes in
/// band with the first pre-key message of a linked device, the frames of a removed device, and the
/// spare bundle a pre-key message uses up.
@Suite(.timeLimit(.minutes(2)))
struct RatchetDevicesTests {
  private static let bobRoot = "did:peer:2.EzBob"

  let clock = ManualClock(wallMillis: 1_800_000_000_000)
  let verifier = FakeDeviceVerifier()

  private func alice() throws -> RatchetPeer {
    let alice = try RatchetPeer(
      did: "did:peer:2.EzAlice", clock: clock, seed: 1, verifier: verifier)
    alice.directory.know(alice.did, Self.bobRoot)
    return alice
  }

  /// A linked device of Bob's, with the pre-key message it sends Alice and the list that names it.
  ///
  /// With `spare` the bundle the phone starts from is the one Alice parked with Bob's root, as the
  /// main device hands it over; without, it is any bundle of hers.
  private func linkedDevice(_ alice: RatchetPeer, version: UInt32 = 5, spare: Bool = true)
    async throws -> (device: RatchetPeer, ct: Data, list: Data)
  {
    let phone = try RatchetPeer(did: "did:peer:2.EzBobPhone", clock: clock, seed: 2)
    let bundle = try await alice.service.mintBundle(ourDid: alice.did)
    if spare {
      try await alice.storage.deviceStore.putSpareOut(
        SpareOutRecord(
          ourDid: alice.did, peerDid: Self.bobRoot, otk: Base64Url.encode(bundle.otk), parkedAt: 1))
    }
    _ = try await phone.service.startOutbound(ourDid: phone.did, peerDid: alice.did, bundle: bundle)
    let ik = try await phone.service.mintBundle(ourDid: phone.did).ik
    let list = FakeDeviceVerifier.blob(root: Self.bobRoot, version: version)
    verifier.accepts(
      list,
      as: VerifiedDevices(
        version: version, rootDid: Self.bobRoot, devices: [ListedDevice(did: phone.did, ik: ik)],
        tag: "Mis1xoE18FI"))
    return (phone, try await phone.seal("m-1", to: alice), list)
  }

  private func frame(_ alice: RatchetPeer, from phone: RatchetPeer, ct: Data, list: Data?)
    -> RatchetFrame
  {
    RatchetFrame(
      ourDid: alice.did, peerDid: phone.did, to: [alice.did], ct: ct, frameDigest: "d-1",
      createdTimeSeconds: clock.currentTimeMillis / 1_000, devices: list)
  }

  @Test("a list that comes in band names the sender, pins its key and admits the frame")
  func inBandListAdmitsTheSender() async throws {
    let alice = try alice()
    let (phone, ct, list) = try await linkedDevice(alice)

    let admitted = try await alice.service.admits(frame(alice, from: phone, ct: ct, list: list))

    #expect(admitted)
    #expect(try await alice.service.rootOf(phone.did) == Self.bobRoot)
    let pinned = try await alice.storage.ratchet.getPeer(ourDid: alice.did, peerDid: phone.did)
    #expect(pinned?.peerIk?.count == 32)
  }

  @Test("a list that does not name the sender admits nothing")
  func listWithoutTheSender() async throws {
    let alice = try alice()
    let (phone, ct, list) = try await linkedDevice(alice)
    let other = try RatchetPeer(did: "did:peer:2.EzBobOther", clock: clock, seed: 3)

    let admitted = try await alice.service.admits(frame(alice, from: other, ct: ct, list: list))

    #expect(!admitted)
    #expect(try await alice.service.rootOf(phone.did) == Self.bobRoot)
  }

  @Test(
    "a list in band on another one-time key is ignored, and the frame of an unknown DID dropped")
  func otherKeyIsIgnored() async throws {
    let alice = try alice()
    let (phone, ct, list) = try await linkedDevice(alice, spare: false)
    try await alice.storage.deviceStore.putSpareOut(
      SpareOutRecord(ourDid: alice.did, peerDid: Self.bobRoot, otk: "another", parkedAt: 1))

    #expect(try await alice.service.admits(frame(alice, from: phone, ct: ct, list: list)) == false)

    #expect(try await alice.storage.deviceStore.list(root: Self.bobRoot) == nil)
    #expect(try await alice.service.rootOf(phone.did) == phone.did)
  }

  @Test("a list in band on a spare that is used up is ignored")
  func usedSpareIsVoid() async throws {
    let alice = try alice()
    let (phone, ct, list) = try await linkedDevice(alice)
    _ = try await alice.storage.deviceStore.consumeSpareOut(
      ourDid: alice.did, peerDid: Self.bobRoot, now: 2)

    #expect(try await alice.service.admits(frame(alice, from: phone, ct: ct, list: list)) == false)
    #expect(try await alice.storage.deviceStore.list(root: Self.bobRoot) == nil)
  }

  @Test("a listed device with a void spare opens, and the list stays as it is")
  func listedDeviceWithVoidSpare() async throws {
    let alice = try alice()
    let (phone, ct, list) = try await linkedDevice(alice, version: 5)
    #expect(try await alice.service.admits(frame(alice, from: phone, ct: ct, list: list)))
    _ = try await alice.receive(ct, from: phone)
    let newer = FakeDeviceVerifier.blob(root: Self.bobRoot, version: 9)
    verifier.accepts(
      newer,
      as: VerifiedDevices(version: 9, rootDid: Self.bobRoot, devices: [], tag: "AAAAAAAAAAA"))
    let again = try await phone.seal("m-2", to: alice)

    #expect(try await alice.service.admits(frame(alice, from: phone, ct: again, list: newer)))

    #expect(try await alice.storage.deviceStore.list(root: Self.bobRoot)?.version == 5)
    #expect(try await alice.service.rootOf(phone.did) == Self.bobRoot)
  }

  @Test("a frame that does not decrypt leaves its in-band list unapplied")
  func undecryptableFrameAppliesNothing() async throws {
    let alice = try alice()
    let (phone, ct, list) = try await linkedDevice(alice)
    var broken = ct
    broken[broken.count - 1] ^= 0xFF

    #expect(
      try await alice.service.admits(frame(alice, from: phone, ct: broken, list: list)) == false)
    #expect(try await alice.storage.deviceStore.list(root: Self.bobRoot) == nil)
  }

  @Test("a device the root removed is dropped, and its sessions are gone")
  func removedDeviceIsDropped() async throws {
    let alice = try alice()
    let (phone, ct, list) = try await linkedDevice(alice)
    #expect(try await alice.service.admits(frame(alice, from: phone, ct: ct, list: list)))
    _ = try await alice.receive(ct, from: phone)
    let removal = FakeDeviceVerifier.blob(root: Self.bobRoot, version: 6)
    verifier.accepts(
      removal,
      as: VerifiedDevices(version: 6, rootDid: Self.bobRoot, devices: [], tag: "AAAAAAAAAAA"))

    _ = try await alice.intake?.apply(removal, ourDid: alice.did)

    #expect(try await alice.service.rootOf(phone.did) == phone.did)
    #expect(try await !alice.service.hasSession(ourDid: alice.did, peerDid: phone.did))
    let again = frame(alice, from: phone, ct: ct, list: nil)
    #expect(try await alice.service.admits(again) == false)
  }

  /// What was let in before a removal and reaches the ratchet's transaction after it.
  enum Late: CaseIterable {
    case frame, initEnvelope, resetRequest
  }

  @Test("nothing under way when a device is removed records it again", arguments: Late.allCases)
  func lateWorkRecordsNothing(_ late: Late) async throws {
    let alice = try alice()
    let (phone, ct, list) = try await linkedDevice(alice)
    #expect(try await alice.service.admits(frame(alice, from: phone, ct: ct, list: list)))
    // What the directory said of it before the removal
    alice.directory.know(alice.did, phone.did)
    let envelope = try #require(
      try await phone.service.buildInit(ourDid: phone.did, peerDid: alice.did, reason: .new))
    let body = try #require(try JSONObject(parsing: envelope).optJSONObject("body"))
    try await alice.storage.deviceStore.retire(phone.did, now: 3)
    try await alice.service.forgetDevice(phone.did)

    switch late {
    case .frame:
      #expect(try await alice.receive(ct, from: phone).row == nil)
    case .initEnvelope:
      let outcome = try await alice.service.acceptInit(
        ourDid: alice.did, peerDid: phone.did,
        createdTimeSeconds: clock.currentTimeMillis / 1_000, body: body)
      #expect(outcome == .refusedUnknownPeer)
    case .resetRequest:
      let asked = try await alice.service.buildInit(
        ourDid: alice.did, peerDid: phone.did, reason: .failed)
      #expect(asked == nil)
    }

    #expect(try await alice.storage.ratchet.getPeer(ourDid: alice.did, peerDid: phone.did) == nil)
    #expect(try await !alice.service.hasSession(ourDid: alice.did, peerDid: phone.did))
  }

  /// Alice, with a spare parked with Bob's root under `otk`, or under the key of the bundle she
  /// hands Bob when `otk` is nil; the roots it was spent on.
  private func spareRun(otk: String?) async throws -> [String] {
    let alice = try alice()
    let bob = try RatchetPeer(did: Self.bobRoot, clock: clock, seed: 2)
    let bundle = try await alice.service.mintBundle(ourDid: alice.did)
    try await alice.storage.deviceStore.putSpareOut(
      SpareOutRecord(
        ourDid: alice.did, peerDid: Self.bobRoot, otk: otk ?? Base64Url.encode(bundle.otk),
        parkedAt: 1))
    let used = OSAllocatedUnfairLock<[String]>(initialState: [])
    alice.service.setSpareUsedHandler { ours, root in used.withLock { $0.append("\(ours) \(root)") }
    }
    _ = try await bob.service.startOutbound(ourDid: bob.did, peerDid: alice.did, bundle: bundle)

    _ = try await alice.receive(try await bob.seal("m-1", to: alice), from: bob)
    _ = try await alice.receive(try await bob.seal("m-2", to: alice), from: bob)
    return used.withLock { $0 }
  }

  @Test("a pre-key message that uses the parked spare owes a new one, once")
  func usedSpareIsReplaced() async throws {
    #expect(try await spareRun(otk: nil) == ["did:peer:2.EzAlice \(Self.bobRoot)"])
  }

  @Test("a pre-key message that names another one-time key leaves the spare parked")
  func otherKeyKeepsTheSpare() async throws {
    #expect(try await spareRun(otk: "o").isEmpty)
  }
}
