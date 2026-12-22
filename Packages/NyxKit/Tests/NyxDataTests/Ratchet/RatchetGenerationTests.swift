import Foundation
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxNetwork
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxData
@testable import NyxPersistence

extension FakeDeviceVerifier {
  /// A list blob in the real layout that names `devices`, made unique by `version`.
  static func blob(root: String, version: UInt32, devices: [String]) -> Data {
    var bytes = Array("NYXD".utf8) + [0x01]
    bytes += withUnsafeBytes(of: version.bigEndian, Array.init)
    let did = Array(root.utf8)
    bytes += [UInt8(did.count >> 8), UInt8(did.count & 0xFF)] + did + [UInt8(devices.count)]
    for device in devices {
      let id = Array(device.utf8)
      bytes += [UInt8(id.count >> 8), UInt8(id.count & 0xFF)] + id
      bytes += [UInt8](repeating: 4, count: 32)
    }
    return Data(bytes + [UInt8](repeating: 0, count: 64))
  }
}

/// A list generation (navia's `docs/protocol.md`, 7.6): an accepted `init` that brings another
/// identity key than the pinned one makes the lists of the root start over, and a restored main
/// device tells its list and its listed devices.
@Suite(.timeLimit(.minutes(2)))
struct RatchetGenerationTests {
  private static let alice = "did:peer:2.EzAlice"
  private static let d1 = "did:peer:2.EzAliceD1"
  private static let t = "did:peer:2.EzAliceT"
  private static let ik1 = Data(repeating: 1, count: 32)
  private static let ik2 = Data(repeating: 2, count: 32)

  let clock = ManualClock(wallMillis: 1_800_000_000_000)
  let verifier = FakeDeviceVerifier()

  /// Bob, who holds Alice's list {D1, T} at the highest version, with a session to each of them,
  /// a spare parked with her and one she parked with him.
  private func bob() async throws -> RatchetPeer { try await world().bob }

  /// Bob as `bob()` has him, and the first account of Alice's, the one whose key he pinned.
  private func world() async throws -> (bob: RatchetPeer, old: RatchetPeer) {
    let bob = try RatchetPeer(did: "did:peer:2.EzBob", clock: clock, seed: 2, verifier: verifier)
    bob.directory.know(bob.did, Self.alice)
    let old = try RatchetPeer(did: Self.alice, clock: clock, seed: 1)
    _ = try await old.service.startOutbound(
      ourDid: old.did, peerDid: bob.did, bundle: try await bob.service.mintBundle(ourDid: bob.did))
    _ = try await bob.receive(try await old.seal("m-1", to: bob), from: old)

    let list = FakeDeviceVerifier.blob(
      root: Self.alice, version: .max, devices: [Self.d1, Self.t])
    verifier.accepts(
      list,
      as: VerifiedDevices(
        version: .max, rootDid: Self.alice,
        devices: [
          ListedDevice(did: Self.d1, ik: Self.ik1), ListedDevice(did: Self.t, ik: Self.ik2),
        ],
        tag: "old-tag-0001"))
    _ = try await bob.intake?.apply(list, ourDid: bob.did)
    for (index, did) in [Self.d1, Self.t].enumerated() {
      let device = try RatchetPeer(did: did, clock: clock, seed: UInt8(10 + index))
      _ = try await bob.service.startOutbound(
        ourDid: bob.did, peerDid: did, bundle: try await device.service.mintBundle(ourDid: did))
    }
    let store = bob.storage.deviceStore
    try await store.putSpareOut(
      SpareOutRecord(ourDid: bob.did, peerDid: Self.alice, otk: "spare", parkedAt: 1))
    try await store.putSpareIn(
      SpareInRecord(
        peerDid: Self.alice, ourDid: bob.did, otk: "o", kem: "k", caps: 1, receivedAt: 1))
    try await bob.storage.insert(
      conversationRecord(
        id: "chat",
        participants: [
          participant(bob.did, "Me", isCurrentUser: true, role: .owner),
          participant(Self.alice, "Alice", isCurrentUser: false),
        ], unreadCount: 0, timestamp: 1))
    try await MessageControlOutboxStore(database: bob.storage.database).enqueue(
      MessageControlOutboxRecord(
        kind: "SPARE", conversationId: "chat", recipientDid: Self.alice, queuedAt: 1))
    return (bob, old)
  }

  /// Alice after a restore: new ratchet keys and, when `list` is set, the list she signed.
  private func restoredAlice(listing devices: [String]?) async throws -> RatchetPeer {
    let alice = try RatchetPeer(
      did: Self.alice, clock: clock, seed: 5, verifier: FakeDeviceVerifier())
    if let devices {
      let blob = FakeDeviceVerifier.blob(root: Self.alice, version: 7, devices: devices)
      verifier.accepts(
        blob,
        as: VerifiedDevices(
          version: 7, rootDid: Self.alice,
          devices: devices.map { ListedDevice(did: $0, ik: Self.ik1) }, tag: "new-tag-0001"))
      try await alice.storage.deviceStore.putList(
        DeviceListRecord(
          rootDid: Self.alice, own: true, version: 7, tag: "new-tag-0001", blob: blob))
    }
    return alice
  }

  /// The body of the `restored` `init` Alice sends Bob, one minute after the last frame.
  private func initBody(
    _ alice: RatchetPeer, to bob: RatchetPeer, reason: InitReason = .restored
  ) async throws -> JSONObject {
    clock.advance(by: .seconds(60))
    let envelope = try #require(
      try await alice.service.buildInit(ourDid: alice.did, peerDid: bob.did, reason: reason))
    return try #require(try JSONObject(parsing: envelope).optJSONObject("body"))
  }

  private func accept(_ body: JSONObject, at bob: RatchetPeer) async throws -> InitOutcome {
    try await bob.service.acceptInit(
      ourDid: bob.did, peerDid: Self.alice, createdTimeSeconds: clock.currentTimeMillis / 1_000,
      body: body)
  }

  private func listed(_ bob: RatchetPeer) async throws -> [String] {
    try await bob.storage.deviceStore.linkedDevices(of: Self.alice).map(\.deviceDid)
  }

  // MARK: - 3: a new generation

  @Test(
    "a new identity key with a list starts a generation: the list, its devices, spares and chat line"
  )
  func newGeneration() async throws {
    let bob = try await bob()
    let body = try await initBody(try await restoredAlice(listing: [Self.d1]), to: bob)

    #expect(try await accept(body, at: bob) == .acceptedNewKey)

    let store = bob.storage.deviceStore
    #expect(try await listed(bob) == [Self.d1])
    #expect(try await store.list(root: Self.alice)?.version == 7)
    #expect(try await store.device(Self.t)?.retiredAt != nil)
    #expect(try await bob.service.hasSession(ourDid: bob.did, peerDid: Self.d1))
    #expect(try await !bob.service.hasSession(ourDid: bob.did, peerDid: Self.t))
    #expect(try await store.spareOut(ourDid: bob.did, peerDid: Self.alice) == nil)
    #expect(try await store.spareIn(peerDid: Self.alice, ourDid: bob.did) == nil)
    let queued = try await MessageControlOutboxStore(database: bob.storage.database).getAll()
    #expect(queued.filter { $0.kind == "SPARE" }.isEmpty)
    #expect(bob.directory.restored == [RatchetPair(ourDid: bob.did, peerDid: Self.alice)])
  }

  @Test("a new generation nudges the session, so its spare is parked at once")
  func newGenerationNudgesTheSession() async throws {
    let bob = try await bob()
    var ready = bob.service.sessionReady.makeAsyncIterator()
    let body = try await initBody(try await restoredAlice(listing: [Self.d1]), to: bob)

    _ = try await accept(body, at: bob)

    #expect(await ready.next() == SessionReady(ourDid: bob.did, peerDid: Self.alice))
  }

  // MARK: - 4: what leaves a root with no linked device

  @Test(
    "a generation with no list, a list that does not verify or a list of another root leaves none")
  func noLinkedDevice() async throws {
    // no `devices` member at all
    let bare = try await bob()
    let one = try await restoredAlice(listing: nil)
    _ = try await accept(try await initBody(one, to: bare), at: bare)
    #expect(try await listed(bare).isEmpty)
    #expect(try await bare.storage.deviceStore.list(root: Self.alice) == nil)

    // a signature the verifier refuses
    let unsigned = try await bob()
    var body = try await initBody(try await restoredAlice(listing: [Self.d1]), to: unsigned)
    body.put(
      RatchetWire.fieldDevices,
      Base64Url.encode(FakeDeviceVerifier.blob(root: Self.alice, version: 9, devices: [Self.d1])))
    _ = try await accept(body, at: unsigned)
    #expect(try await listed(unsigned).isEmpty)

    // a list signed under another root
    let other = try await bob()
    var foreign = try await initBody(try await restoredAlice(listing: [Self.d1]), to: other)
    let blob = FakeDeviceVerifier.blob(root: "did:peer:2.EzMallory", version: 7, devices: [Self.d1])
    verifier.accepts(
      blob,
      as: VerifiedDevices(
        version: 7, rootDid: "did:peer:2.EzMallory",
        devices: [ListedDevice(did: Self.d1, ik: Self.ik1)], tag: "other-tag-01"))
    foreign.put(RatchetWire.fieldDevices, Base64Url.encode(blob))
    _ = try await accept(foreign, at: other)
    #expect(try await listed(other).isEmpty)
  }

  @Test("a device the root retired is left out of the new list, not a reason to refuse it")
  func retiredDeviceIsLeftOut() async throws {
    let bob = try await bob()
    let store = bob.storage.deviceStore
    try await store.retire(Self.t, now: 5)
    let body = try await initBody(
      try await restoredAlice(listing: [Self.d1, Self.t]), to: bob)

    _ = try await accept(body, at: bob)

    #expect(try await listed(bob) == [Self.d1])
    #expect(try await store.device(Self.t)?.retiredAt == 5)
  }

  @Test("a restored init from our own root starts no generation: the list is ours")
  func ownRootStartsNoGeneration() async throws {
    let bob = try await bob()
    let store = bob.storage.deviceStore
    let before = try #require(try await store.list(root: Self.alice))
    try await store.putList(
      DeviceListRecord(
        rootDid: Self.alice, own: true, version: before.version, tag: before.tag, blob: before.blob)
    )
    let body = try await initBody(try await restoredAlice(listing: [Self.d1]), to: bob)

    _ = try await accept(body, at: bob)

    #expect(try await store.list(root: Self.alice)?.tag == before.tag)
    #expect(try await listed(bob) == [Self.d1, Self.t])
  }

  // MARK: - 5: the pinned key changes nothing

  @Test("an init with the pinned identity key changes no list, whatever it carries")
  func pinnedKeyKeepsTheList() async throws {
    let (bob, old) = try await world()
    let store = bob.storage.deviceStore
    let before = try await store.list(root: Self.alice)
    var body = try await initBody(old, to: bob, reason: .failed)
    let blob = FakeDeviceVerifier.blob(root: Self.alice, version: 8, devices: [])
    verifier.accepts(
      blob,
      as: VerifiedDevices(version: 8, rootDid: Self.alice, devices: [], tag: "other-tag-02"))
    body.put(RatchetWire.fieldDevices, Base64Url.encode(blob))

    #expect(try await accept(body, at: bob) == .accepted)

    #expect(try await store.list(root: Self.alice) == before)
    #expect(try await listed(bob) == [Self.d1, Self.t])
    #expect(bob.directory.restored.isEmpty)
  }

  // MARK: - 6: the old phone

  @Test("after the restored init, the old phone's frames and its old spare pin nothing")
  func stolenMainPinsNothing() async throws {
    let (bob, stolen) = try await world()
    // the spare Bob parked with Alice's old phone, and a device that starts from it
    let spare = try await bob.service.mintBundle(ourDid: bob.did)
    try await bob.storage.deviceStore.putSpareOut(
      SpareOutRecord(
        ourDid: bob.did, peerDid: Self.alice, otk: Base64Url.encode(spare.otk), parkedAt: 1))
    let phone = try RatchetPeer(did: "did:peer:2.EzAliceP", clock: clock, seed: 3)
    _ = try await phone.service.startOutbound(ourDid: phone.did, peerDid: bob.did, bundle: spare)
    let ct = try await phone.seal("m-3", to: bob)
    let higher = FakeDeviceVerifier.blob(root: Self.alice, version: .max, devices: [phone.did])
    verifier.accepts(
      higher,
      as: VerifiedDevices(
        version: .max, rootDid: Self.alice,
        devices: [ListedDevice(did: phone.did, ik: Self.ik1)], tag: "high-tag-001"))
    let frame = RatchetFrame(
      ourDid: bob.did, peerDid: phone.did, to: [bob.did], ct: ct, frameDigest: "d-9",
      createdTimeSeconds: clock.currentTimeMillis / 1_000, devices: higher)
    let kept = try await stolen.seal("m-2", to: bob)

    let body = try await initBody(try await restoredAlice(listing: [Self.d1]), to: bob)
    _ = try await accept(body, at: bob)
    let before = try await bob.storage.deviceStore.list(root: Self.alice)

    // a frame under the old session no longer opens
    #expect(try await bob.receive(kept, from: stolen).dropReason != nil)
    // a higher list in band on the spare Bob parked before applies nothing, and its device is dropped
    #expect(try await bob.service.admits(frame) == false)
    #expect(try await bob.storage.deviceStore.list(root: Self.alice) == before)
    #expect(try await listed(bob) == [Self.d1])
  }

  // MARK: - 7: the sender

  @Test("a restored main device's init carries its list; a one-device account's has no devices")
  func senderCarriesTheList() async throws {
    let bob = try RatchetPeer(did: "did:peer:2.EzBob", clock: clock, seed: 2)
    let withList = try await initBody(try await restoredAlice(listing: [Self.d1]), to: bob)
    let blob = try #require(RatchetWire.devices(ofInitBody: withList))
    #expect(DeviceListBlob.devices(of: blob) == [Self.d1])

    let single = try RatchetPeer(
      did: Self.alice, clock: clock, seed: 5, verifier: FakeDeviceVerifier())
    let plain = try await initBody(single, to: bob)
    #expect(!plain.has(RatchetWire.fieldDevices))
    let noDevice = try await initBody(
      try await restoredAlice(listing: []), to: bob, reason: .new)
    #expect(!noDevice.has(RatchetWire.fieldDevices))
  }
}
