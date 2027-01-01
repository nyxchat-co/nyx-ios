import Foundation
import NyxDomain
import NyxFoundation
import NyxLogicTestSupport
import NyxNavia
import NyxProtocol
import Testing
import os

@testable import NyxData
@testable import NyxPersistence

/// `RatchetSealer`, the pack choke point's ratchet, over the real engine
/// (navia's `docs/protocol.md`): nyx-android's `RatchetSealerTest`.
@Suite(.timeLimit(.minutes(2)))
struct RatchetSealerTests {
  let clock = ManualClock(wallMillis: 1_800_000_000_000)

  private func sealer(for peer: RatchetPeer, held: Set<String> = []) -> RatchetSealer {
    RatchetSealer(
      service: { peer.service }, devices: { peer.storage.devices },
      firstWriteHeld: { held.contains($0) }, introductions: nil, clock: clock)
  }

  private func peers() throws -> (alice: RatchetPeer, bob: RatchetPeer) {
    (
      try RatchetPeer(did: "did:peer:2.EzAlice", clock: clock, seed: 1),
      try RatchetPeer(did: "did:peer:2.EzBob", clock: clock, seed: 2)
    )
  }

  @Test("nothing is sealed from a DID that may not be written from yet, and no init is asked for")
  func heldDidSealsNothing() async throws {
    let (alice, bob) = try peers()
    let bundle = try await bob.service.mintBundle(ourDid: bob.did)
    _ = try await alice.service.startOutbound(ourDid: alice.did, peerDid: bob.did, bundle: bundle)
    let held = sealer(for: alice, held: [alice.did])

    await #expect(throws: RatchetNoSessionError.self) {
      try await held.seal(
        RatchetOutbound(id: "m-1", type: RatchetPeer.chatType, body: "hello"), from: alice.did,
        to: bob.did)
    }

    #expect(try await held.awaits(from: alice.did, to: bob.did))
    #expect(alice.initSender.all.isEmpty)
    #expect(try await !sealer(for: alice).awaits(from: alice.did, to: bob.did))
  }

  @Test(
    "no init leaves a DID that may not be written from yet, and one leaves once it may",
    arguments: [true, false])
  func heldDidSendsNoInit(held: Bool) async throws {
    let (alice, bob) = try peers()
    let wire = FakeWhistleWire()
    wire.carry(alice.did, up: true)
    let sender = RatchetInitSender(
      service: { alice.service },
      navia: NaviaManager(
        keyGate: KeyGate(),
        mediatorOrigin: MediatorOriginConfig(origin: "https://mediator.example")),
      webSocket: FakeWebSocketRepository(connected: true), whistleWire: wire,
      firstWriteHeld: { _ in held })

    await sender.send(ourDid: alice.did, peerDid: bob.did, reason: .new, haveUntil: nil)

    if held {
      try await Task.sleep(for: .milliseconds(200))
      #expect(wire.sent.isEmpty)
    } else {
      await waitUntil { !wire.sent.isEmpty }
      #expect(wire.sent.map(\.whistleDid) == [alice.did])
    }
  }

  @Test("a peer message leaves as the ratchet's message, and opens at the peer under its own id")
  func sealsAndOpens() async throws {
    let (alice, bob) = try peers()
    let bundle = try await bob.service.mintBundle(ourDid: bob.did)
    _ = try await alice.service.startOutbound(ourDid: alice.did, peerDid: bob.did, bundle: bundle)

    let outer = try await sealer(for: alice).seal(
      RatchetOutbound(id: "m-1", type: RatchetPeer.chatType, body: "hello"), from: alice.did,
      to: bob.did)

    #expect(outer.type == RatchetWire.typeMsg)
    #expect(outer.id != "m-1")
    #expect(!outer.body.contains("hello"))
    let ct = try #require(RatchetWire.ct(ofOuterBody: outer.body))
    let opened = try await bob.receive(ct, from: alice)
    #expect(opened.row?.messageId == "m-1")
  }

  @Test(
    "the time a resend names goes into the inner message, and a send that names none carries none"
  )
  func sentAtGoesIntoTheInnerMessage() async throws {
    let (alice, bob) = try peers()
    let bundle = try await bob.service.mintBundle(ourDid: bob.did)
    _ = try await alice.service.startOutbound(ourDid: alice.did, peerDid: bob.did, bundle: bundle)
    let sealer = sealer(for: alice)

    let resend = try await sealer.seal(
      RatchetOutbound(id: "m-1", type: RatchetPeer.chatType, body: "a", sentAt: 1_700_000_000_000),
      from: alice.did, to: bob.did)
    let first = try await sealer.seal(
      RatchetOutbound(id: "m-2", type: RatchetPeer.chatType, body: "b"), from: alice.did,
      to: bob.did)

    let seen = OSAllocatedUnfairLock(initialState: [String: Int64?]())
    for outer in [resend, first] {
      let ct = try #require(RatchetWire.ct(ofOuterBody: outer.body))
      _ = try await bob.receive(ct, from: alice) { inner in
        seen.withLock { $0[inner.id] = .some(inner.sentAt) }
        // Its own time of sealing is there as ever
        #expect(inner.createdTime == 1_800_000_000_000)
        return "doc"
      }
    }
    #expect(seen.withLock { $0["m-1"] } == .some(1_700_000_000_000))
    #expect(seen.withLock { $0["m-2"] } == .some(nil))
    #expect(!resend.body.contains("1700000000000"), "the time stays inside the ciphertext")
  }

  @Test("only a copy to whom we record as a group's admin says so")
  func onlyTheAdminIsTold() async throws {
    let (alice, bob) = try peers()
    let bundle = try await bob.service.mintBundle(ourDid: bob.did)
    _ = try await alice.service.startOutbound(ourDid: alice.did, peerDid: bob.did, bundle: bundle)
    let sealer = sealer(for: alice)
    func send(_ id: String) async throws {
      let outer = try await sealer.seal(
        RatchetOutbound(id: id, type: RatchetPeer.chatType, body: "a"), from: alice.did,
        to: bob.did)
      _ = try await bob.receive(
        try #require(RatchetWire.ct(ofOuterBody: outer.body)), from: alice)
    }

    try await send("m-1")
    #expect(bob.directory.told.isEmpty)
    alice.directory.admin(alice.did, bob.did)
    try await send("m-2")

    #expect(bob.directory.told == ["adm \(bob.did) \(alice.did)"])
  }

  @Test("nothing is sealed for a pair held since a call, and no session is asked for")
  func heldPair() async throws {
    let (alice, bob) = try peers()
    let bundle = try await bob.service.mintBundle(ourDid: bob.did)
    _ = try await bob.service.startOutbound(
      ourDid: bob.did, peerDid: alice.did,
      bundle: try await alice.service.mintBundle(ourDid: alice.did))
    _ = try await alice.service.startOutbound(ourDid: alice.did, peerDid: bob.did, bundle: bundle)
    let ct = try await alice.seal("m-1", to: bob)
    _ = await bob.service.openLive(
      ourDid: bob.did, peerDid: alice.did, ciphertext: ct, accept: { _ in true }, held: { _ in })
    let sealer = sealer(for: bob)

    await #expect(throws: RatchetNoSessionError.self) {
      try await sealer.seal(
        RatchetOutbound(id: "m-2", type: RatchetPeer.chatType, body: "hi"), from: bob.did,
        to: alice.did)
    }
    #expect(try await sealer.awaits(from: bob.did, to: alice.did))
    #expect(bob.initSender.all.isEmpty)

    await bob.service.releaseHeld()

    #expect(try await !sealer.awaits(from: bob.did, to: alice.did))
    _ = try await sealer.seal(
      RatchetOutbound(id: "m-3", type: RatchetPeer.chatType, body: "hi"), from: bob.did,
      to: alice.did)
  }

  @Test("a message to a peer whose device list is known names its tag, and one to any other none")
  func namesTheListItUsed() async throws {
    let (alice, bob) = try peers()
    let bundle = try await bob.service.mintBundle(ourDid: bob.did)
    _ = try await alice.service.startOutbound(ourDid: alice.did, peerDid: bob.did, bundle: bundle)
    let sealer = sealer(for: alice)
    let unlisted = try await sealer.seal(
      RatchetOutbound(id: "m-1", type: RatchetPeer.chatType, body: "a"), from: alice.did,
      to: bob.did)
    _ = try await alice.storage.deviceStore.apply(
      DeviceListRecord(
        rootDid: bob.did, own: false, version: 3, tag: "Mis1xoE18FI", blob: Data([1])),
      devices: [], now: 1)
    let listed = try await sealer.seal(
      RatchetOutbound(id: "m-2", type: RatchetPeer.chatType, body: "b"), from: alice.did,
      to: bob.did)

    let seen = OSAllocatedUnfairLock(initialState: [String: String?]())
    for outer in [unlisted, listed] {
      let ct = try #require(RatchetWire.ct(ofOuterBody: outer.body))
      _ = try await bob.receive(ct, from: alice) { inner in
        seen.withLock { $0[inner.id] = .some(inner.dl) }
        return "doc"
      }
    }
    #expect(seen.withLock { $0["m-1"] } == .some(nil))
    #expect(seen.withLock { $0["m-2"] } == .some("Mis1xoE18FI"))
  }

  @Test("a linked device sends from its own DID, the main device and a single device from the root")
  func sendsFromThisDevicesDid() async throws {
    let (alice, _) = try peers()
    let sealer = sealer(for: alice)

    #expect(try await sealer.senderDid(forRoot: alice.did) == alice.did)

    _ = try await alice.storage.deviceStore.apply(
      DeviceListRecord(rootDid: alice.did, own: true, version: 1, tag: "t", blob: Data()),
      devices: [
        DeviceRecord(
          rootDid: alice.did, deviceDid: "did:peer:2.EzAliceLinked", ik: Data(count: 32),
          thisDevice: true)
      ], now: 1)

    #expect(try await sealer.senderDid(forRoot: alice.did) == "did:peer:2.EzAliceLinked")
  }

  @Test("the bare send types leave unsealed")
  func bareTypesAreNotSealed() async throws {
    let (alice, bob) = try peers()
    for type in RatchetWire.bareSendTypes {
      let message = RatchetOutbound(id: "i-1", type: type, body: "{}")

      let out = try await sealer(for: alice).seal(message, from: alice.did, to: bob.did)

      #expect(out.type == type)
      #expect(out.id == "i-1")
    }
  }

  @Test("every control frame leaves as the ratchet's message, none bare")
  func controlFramesAreSealed() async throws {
    let (alice, bob) = try peers()
    let bundle = try await bob.service.mintBundle(ourDid: bob.did)
    _ = try await alice.service.startOutbound(ourDid: alice.did, peerDid: bob.did, bundle: bundle)
    let types: [DIDCommType] = [
      .chatTimer, .reaction, .messageEdit, .messageDelete, .contactConfirm,
    ]

    for (index, type) in types.enumerated() {
      let id = "control-\(index)"
      let body = #"{"marker":"control-body-\#(index)"}"#

      let outer = try await sealer(for: alice).seal(
        RatchetOutbound(id: id, type: type.rawValue, body: body), from: alice.did, to: bob.did)

      #expect(outer.type == RatchetWire.typeMsg, "\(type)")
      #expect(outer.id != id, "\(type)")
      #expect(!outer.body.contains("control-body"), "\(type)")
      let ct = try #require(RatchetWire.ct(ofOuterBody: outer.body))
      let opened = try await bob.receive(ct, from: alice)
      #expect(opened.row?.messageId == id, "\(type)")
    }
  }

  @Test("a pair with no session throws, and asks the peer for one")
  func noSessionAsksForOne() async throws {
    let (alice, bob) = try peers()

    await #expect(throws: RatchetNoSessionError.self) {
      _ = try await sealer(for: alice).seal(
        RatchetOutbound(id: "m-1", type: RatchetPeer.chatType, body: "hello"), from: alice.did,
        to: bob.did)
    }

    #expect(alice.initSender.all.map(\.peerDid) == [bob.did])
    #expect(alice.initSender.all.first?.reason == .new)
  }

  @Test("a frame that is no message of the user asks no linked device for a session")
  func noInitForADeviceOfAFrameThatIsNoMessage() async throws {
    let (alice, bob) = try peers()
    let phone = "did:peer:2.EzBobPhone"
    try await alice.storage.listDevices(bob.did, [phone])
    let message = RatchetOutbound(id: "c-1", type: RatchetPeer.chatType, body: "{}")

    await #expect(throws: RatchetNoSessionError.self) {
      try await NoDeviceInit.$active.withValue(true) {
        _ = try await sealer(for: alice).seal(message, from: alice.did, to: phone)
      }
    }
    #expect(alice.initSender.all.isEmpty)

    await #expect(throws: RatchetNoSessionError.self) {
      _ = try await sealer(for: alice).seal(message, from: alice.did, to: phone)
    }
    #expect(alice.initSender.all.map(\.peerDid) == [phone])
  }

  @Test("a frame that is no message of the user still asks a plain peer for a session")
  func initForAPlainPeerOfAFrameThatIsNoMessage() async throws {
    let (alice, bob) = try peers()
    let message = RatchetOutbound(id: "c-1", type: RatchetPeer.chatType, body: "{}")

    await #expect(throws: RatchetNoSessionError.self) {
      try await NoDeviceInit.$active.withValue(true) {
        _ = try await sealer(for: alice).seal(message, from: alice.did, to: bob.did)
      }
    }

    #expect(alice.initSender.all.map(\.peerDid) == [bob.did])
  }

  /// A linked device `did` of the root `root`, whose own list is `list`.
  private func linkedDevice(_ did: String, of root: String, list: Data) async throws
    -> RatchetPeer
  {
    let device = try RatchetPeer(did: did, clock: clock, seed: 4)
    _ = try await device.storage.deviceStore.apply(
      DeviceListRecord(rootDid: root, own: true, version: 5, tag: "tag5", blob: list),
      devices: [
        DeviceRecord(rootDid: root, deviceDid: did, ik: Data(count: 32), thisDevice: true)
      ], now: 1)
    return device
  }

  @Test("the pre-key messages of a linked device carry its root's list, and no later message does")
  func linkedDeviceSendsItsListOnPreKeyMessages() async throws {
    let (_, bob) = try peers()
    let list = Data([9, 8, 7])
    let device = try await linkedDevice(
      "did:peer:2.EzAlicePhone", of: "did:peer:2.EzAlice", list: list)
    _ = try await device.service.startOutbound(
      ourDid: device.did, peerDid: bob.did,
      bundle: try await bob.service.mintBundle(ourDid: bob.did))
    let sealer = sealer(for: device)

    let first = try await sealer.seal(
      RatchetOutbound(id: "m-1", type: RatchetPeer.chatType, body: "a"), from: device.did,
      to: bob.did)
    let ct = try #require(RatchetWire.ct(ofOuterBody: first.body))
    _ = try await bob.receive(ct, from: device)
    _ = try await device.receive(try await bob.seal("r-1", to: device), from: bob)
    let later = try await sealer.seal(
      RatchetOutbound(id: "m-2", type: RatchetPeer.chatType, body: "b"), from: device.did,
      to: bob.did)

    #expect(RatchetWire.devices(ofOuterBody: first.body) == list)
    #expect(RatchetWire.devices(ofOuterBody: later.body) == nil)
  }

  @Test("the main device sends no list in band")
  func mainDeviceSendsNoListInBand() async throws {
    let (alice, bob) = try peers()
    _ = try await alice.storage.deviceStore.apply(
      DeviceListRecord(rootDid: alice.did, own: true, version: 5, tag: "tag5", blob: Data([1])),
      devices: [], now: 1)
    _ = try await alice.service.startOutbound(
      ourDid: alice.did, peerDid: bob.did,
      bundle: try await bob.service.mintBundle(ourDid: bob.did))

    let outer = try await sealer(for: alice).seal(
      RatchetOutbound(id: "m-1", type: RatchetPeer.chatType, body: "a"), from: alice.did,
      to: bob.did)

    #expect(RatchetWire.devices(ofOuterBody: outer.body) == nil)
  }

  @Test("a linked device asks its own root for the session its per-chat sync needs")
  func linkedDeviceAsksItsRootForASession() async throws {
    let (alice, _) = try peers()
    let device = try await linkedDevice("did:peer:2.EzAlicePhone", of: alice.did, list: Data([1]))
    let message = RatchetOutbound(id: "s-1", type: RatchetPeer.chatType, body: "{}")

    await #expect(throws: RatchetNoSessionError.self) {
      try await NoDeviceInit.$active.withValue(true) {
        _ = try await sealer(for: device).seal(message, from: device.did, to: alice.did)
      }
    }

    #expect(device.initSender.all.map(\.peerDid) == [alice.did])
  }

  @Test("awaits says whether the pair has no session yet")
  func awaitsSession() async throws {
    let (alice, bob) = try peers()
    #expect(try await sealer(for: alice).awaits(from: alice.did, to: bob.did))

    let bundle = try await bob.service.mintBundle(ourDid: bob.did)
    _ = try await alice.service.startOutbound(ourDid: alice.did, peerDid: bob.did, bundle: bundle)

    #expect(try await !sealer(for: alice).awaits(from: alice.did, to: bob.did))
  }

  @Test("the group DID that sorts first asks, and only for members it has no session with")
  func smallerGroupDidMakesTheFirstMove() async throws {
    let small = try RatchetPeer(did: "did:key:zAaa", clock: clock, seed: 1)
    let large = try RatchetPeer(did: "did:key:zBbb", clock: clock, seed: 2)

    try await sealer(for: small).peersAdded(ourGroupDid: small.did, memberDids: [large.did])
    try await sealer(for: large).peersAdded(ourGroupDid: large.did, memberDids: [small.did])

    #expect(small.initSender.all.map(\.peerDid) == [large.did])
    #expect(large.initSender.all.isEmpty)
  }

  @Test("a member removed from a group loses its session and pinned key")
  func removedMemberLosesTheSession() async throws {
    let (alice, bob) = try peers()
    let bundle = try await bob.service.mintBundle(ourDid: bob.did)
    _ = try await alice.service.startOutbound(ourDid: alice.did, peerDid: bob.did, bundle: bundle)

    try await sealer(for: alice).peersRemoved(ourGroupDid: alice.did, memberDids: [bob.did])

    #expect(try await alice.service.hasSession(ourDid: alice.did, peerDid: bob.did) == false)
    #expect(try await alice.storage.ratchet.getPeer(ourDid: alice.did, peerDid: bob.did) == nil)
  }

  @Test("a rebind through the sealer moves the pair, and owes the new peer its first frame")
  func rebindThroughTheSealer() async throws {
    let (alice, bob) = try peers()
    let carol = try RatchetPeer(did: "did:peer:2.EzCarol", clock: clock, seed: 3)
    let ran = OSAllocatedUnfairLock(initialState: false)
    _ = try await alice.service.startOutbound(
      ourDid: alice.did, peerDid: bob.did,
      bundle: try await bob.service.mintBundle(ourDid: bob.did))

    try await sealer(for: alice).rebindPeer(
      ourDid: alice.did, oldPeerDid: bob.did, newPeerDid: carol.did,
      bundle: try await carol.service.mintBundle(ourDid: carol.did),
      alongside: { ran.withLock { $0 = true } })

    #expect(try await alice.service.hasSession(ourDid: alice.did, peerDid: bob.did) == false)
    #expect(try await alice.service.hasSession(ourDid: alice.did, peerDid: carol.did))
    #expect(try await alice.service.owedOf(ourDid: alice.did, peerDid: carol.did)?.hello == true)
    #expect(ran.withLock { $0 }, "the caller's writes ran with the move")
  }

  @Test("forgetting a DID drops its account, sessions and peers")
  func forgetDid() async throws {
    let (alice, bob) = try peers()
    let bundle = try await bob.service.mintBundle(ourDid: bob.did)
    _ = try await alice.service.startOutbound(ourDid: alice.did, peerDid: bob.did, bundle: bundle)

    try await sealer(for: alice).forget(did: alice.did)

    #expect(try await alice.storage.ratchet.getAccount(alice.did) == nil)
    #expect(try await alice.service.hasSession(ourDid: alice.did, peerDid: bob.did) == false)
  }
}
