import Foundation
import NyxFoundation
import NyxNavia
import NyxProtocol
import Testing
import os

@testable import NyxData
@testable import NyxPersistence

/// `DeviceListIntake` and `DeviceFramesRepositoryImpl`: what a peer root's signed list and the
/// frames that carry it change here (navia's `docs/protocol.md`, 7.6).
@Suite(.timeLimit(.minutes(2)))
struct DeviceFramesTests {
  private static let ours = "did:peer:2.EzOurs"
  private static let root = "did:peer:2.EzRoot"
  private static let phone = "did:peer:2.EzRootPhone"
  private static let laptop = "did:peer:2.EzRootLaptop"
  private static let ik = Data(repeating: 6, count: 32)

  private let storage: TestDatabase
  private let directory = FakeRatchetDirectory()
  private let verifier = FakeDeviceVerifier()
  private let intake: DeviceListIntake

  init() throws {
    let storage = try TestDatabase()
    let directory = directory
    let verifier = verifier
    self.storage = storage
    intake = DeviceListIntake(
      store: storage.deviceStore, ratchet: storage.ratchet, peers: directory,
      verify: { try await verifier.verify($0, root: $1) })
    directory.know(Self.ours, Self.root)
  }

  private func list(_ version: UInt32, devices: [String], root: String = root) -> Data {
    let blob = FakeDeviceVerifier.blob(root: root, version: version)
    verifier.accepts(
      blob,
      as: VerifiedDevices(
        version: version, rootDid: root,
        devices: devices.map { ListedDevice(did: $0, ik: Self.ik) },
        tag: "tag-\(version)"))
    return blob
  }

  @Test("a pinned root's list adds its devices and pins their keys")
  func appliesAPinnedRootsList() async throws {
    let outcome = try await intake.apply(list(3, devices: [Self.phone]), ourDid: Self.ours)

    #expect(outcome == .applied(removed: []))
    #expect(try await storage.devices.peerDevices(Self.root) == [Self.phone])
    #expect(try await storage.devices.listTag(Self.root) == "tag-3")
    let pinned = try await storage.ratchet.getPeer(ourDid: Self.ours, peerDid: Self.phone)
    #expect(pinned?.peerIk == Self.ik)
  }

  @Test("a list of a root that is no peer changes nothing")
  func refusesAnUnknownRoot() async throws {
    let blob = list(3, devices: [Self.phone], root: "did:peer:2.EzStranger")

    #expect(try await intake.apply(blob, ourDid: Self.ours) == .refused)
    #expect(try await storage.devices.peerDevices("did:peer:2.EzStranger").isEmpty)
  }

  @Test("a list Navia does not verify changes nothing")
  func refusesABadSignature() async throws {
    let unsigned = FakeDeviceVerifier.blob(root: Self.root, version: 4)

    #expect(try await intake.apply(unsigned, ourDid: Self.ours) == .refused)
    #expect(try await storage.devices.listTag(Self.root) == nil)
  }

  /// The frame that carried it must stay unacknowledged, and a new generation must not take the
  /// closed Navia for a list that does not verify.
  @Test("a list that cannot be checked is thrown, not refused, and retires nothing")
  func aClosedNaviaRefusesNothing() async throws {
    try await intake.apply(list(1, devices: [Self.phone]), ourDid: Self.ours)
    let closed = DeviceListIntake(
      store: storage.deviceStore, ratchet: storage.ratchet, peers: directory,
      verify: { _, _ in throw NaviaClosedError() })
    let next = list(2, devices: [Self.laptop])

    await #expect(throws: NaviaClosedError.self) {
      try await closed.apply(next, ourDid: Self.ours)
    }
    await #expect(throws: NaviaClosedError.self) {
      try await closed.startGeneration(ourDid: Self.ours, root: Self.root, blob: next)
    }

    #expect(try await storage.devices.peerDevices(Self.root) == [Self.phone])
  }

  @Test("a list with a device DID that a chat already uses changes nothing")
  func refusesADeviceDidInUse() async throws {
    directory.use(Self.phone)

    #expect(try await intake.apply(list(3, devices: [Self.phone]), ourDid: Self.ours) == .refused)
    #expect(try await storage.devices.peerDevices(Self.root).isEmpty)
  }

  @Test("a lower or equal version changes nothing")
  func refusesAStaleVersion() async throws {
    _ = try await intake.apply(list(5, devices: [Self.phone]), ourDid: Self.ours)

    #expect(
      try await intake.apply(list(5, devices: [Self.laptop]), ourDid: Self.ours) == .unchanged)
    #expect(
      try await intake.apply(list(4, devices: [Self.laptop]), ourDid: Self.ours) == .unchanged)
    #expect(try await storage.devices.peerDevices(Self.root) == [Self.phone])
  }

  @Test("a list that drops a device retires it and drops its sessions")
  func removalDropsTheSessions() async throws {
    _ = try await intake.apply(list(5, devices: [Self.phone, Self.laptop]), ourDid: Self.ours)
    try await storage.ratchet.putSession(
      RatchetSessionRecord(
        sessionId: "s-1", ourDid: Self.ours, peerDid: Self.phone, session: Data([1]), createdAt: 1,
        lastRxAt: 0))

    let outcome = try await intake.apply(list(6, devices: [Self.laptop]), ourDid: Self.ours)

    #expect(outcome == .applied(removed: [Self.phone]))
    #expect(try await storage.ratchet.sessionCount(ourDid: Self.ours, peerDid: Self.phone) == 0)
    #expect(try await storage.devices.isRetired(Self.phone))
  }

  // MARK: - A rebind

  private static let newRoot = "did:peer:2.EzRootNew"

  private func givenAMovedRoot() async throws {
    _ = try await intake.apply(list(5, devices: [Self.phone, Self.laptop]), ourDid: Self.ours)
    directory.know(Self.ours, Self.newRoot)
  }

  @Test("a closed device stays out until its root sends a list, and no tag goes to the root")
  func aListTakesBackAClosedDevice() async throws {
    let held = list(3, devices: [Self.phone, Self.laptop])
    _ = try await intake.apply(held, ourDid: Self.ours)
    await storage.devices.closed(Self.phone)
    #expect(try await storage.devices.peerDevices(Self.root) == [Self.laptop])
    #expect(try await storage.devices.listTag(forPeer: Self.laptop) == nil)

    // A copy that came beside a device's message is not the root's word
    _ = try await intake.apply(held, ourDid: Self.ours, vouchedBy: Self.phone)
    #expect(try await storage.devices.peerDevices(Self.root) == [Self.laptop])

    _ = try await intake.apply(held, ourDid: Self.ours, expectedRoot: Self.root)
    #expect(try await storage.devices.peerDevices(Self.root) == [Self.phone, Self.laptop])
    #expect(try await storage.devices.listTag(forPeer: Self.laptop) == "tag-3")

    await storage.devices.closed(Self.phone)
    _ = try await intake.apply(list(4, devices: [Self.phone, Self.laptop]), ourDid: Self.ours)
    #expect(try await storage.devices.peerDevices(Self.root) == [Self.phone, Self.laptop])
  }

  @Test("a rebound root's devices follow it, and the list it came with replaces the old one")
  func reboundListIsApplied() async throws {
    try await givenAMovedRoot()

    try await intake.applyRebound(
      ourDid: Self.ours, oldRoot: Self.root, newRoot: Self.newRoot,
      list: list(2, devices: [Self.phone], root: Self.newRoot))

    #expect(try await storage.devices.peerDevices(Self.newRoot) == [Self.phone])
    #expect(try await storage.devices.listTag(Self.root) == nil)
    #expect(try await storage.devices.listTag(Self.newRoot) == "tag-2")
    #expect(try await storage.devices.isRetired(Self.laptop))
  }

  @Test(
    "a rebind with no list, or one that is refused, retires every device and drops its sessions",
    arguments: [true, false])
  func reboundWithoutAListRetiresTheDevices(none: Bool) async throws {
    try await givenAMovedRoot()
    try await storage.ratchet.putSession(
      RatchetSessionRecord(
        sessionId: "s-1", ourDid: Self.ours, peerDid: Self.phone, session: Data([1]), createdAt: 1,
        lastRxAt: 0))
    let unsigned = FakeDeviceVerifier.blob(root: Self.newRoot, version: 3)

    try await intake.applyRebound(
      ourDid: Self.ours, oldRoot: Self.root, newRoot: Self.newRoot, list: none ? nil : unsigned)

    #expect(try await storage.devices.isRetired(Self.phone))
    #expect(try await storage.devices.isRetired(Self.laptop))
    #expect(try await storage.ratchet.sessionCount(ourDid: Self.ours, peerDid: Self.phone) == 0)
    #expect(try await storage.devices.listTag(Self.root) == nil)
  }

  @Test("after a rebind what hangs on the root is told, with a list or without")
  func reboundIsTold() async throws {
    try await givenAMovedRoot()
    let told = OSAllocatedUnfairLock(initialState: 0)
    let verifier = verifier
    let telling = DeviceListIntake(
      store: storage.deviceStore, ratchet: storage.ratchet, peers: directory,
      verify: { try await verifier.verify($0, root: $1) },
      onApplied: { told.withLock { $0 += 1 } })

    try await telling.applyRebound(
      ourDid: Self.ours, oldRoot: Self.root, newRoot: Self.newRoot, list: nil)

    #expect(told.withLock { $0 } == 1)
  }

  @Test("a list signed under another root does not follow the rebind")
  func reboundListOfAnotherRoot() async throws {
    try await givenAMovedRoot()
    directory.know(Self.ours, "did:peer:2.EzOther")

    try await intake.applyRebound(
      ourDid: Self.ours, oldRoot: Self.root, newRoot: Self.newRoot,
      list: list(2, devices: [Self.phone], root: "did:peer:2.EzOther"))

    #expect(try await storage.devices.isRetired(Self.phone))
    #expect(try await storage.devices.peerDevices("did:peer:2.EzOther").isEmpty)
  }

  // MARK: - The frames

  private func document(
    _ type: DIDCommType, body: JSONObject, from: String = root, via: String? = nil
  ) -> String {
    InboundMessageJson.render(
      InboundMessageJson.build(
        id: "f-1", type: type.rawValue, from: from, to: [Self.ours], body: body.serialized() ?? "",
        via: via))
  }

  private func spare() throws -> SpareBundle {
    SpareBundle(
      otk: Data(repeating: 1, count: 32), kem: Data(repeating: 2, count: PeerBundle.kemBytes),
      caps: 3)
  }

  @Test("a spare frame is kept for the device that sent it")
  func keepsASpareForTheSendingDevice() async throws {
    let repository = DeviceFramesRepositoryImpl(
      intake: intake, store: storage.deviceStore, peers: directory, ratchet: { fatalError() })

    try await repository.applySpare(
      messageJson: document(.spare, body: try spare().encoded(), via: Self.phone))

    let kept = try await storage.deviceStore.spareIn(peerDid: Self.phone, ourDid: Self.ours)
    #expect(kept?.otk == Base64Url.encode(Data(repeating: 1, count: 32)))
    #expect(kept?.caps == 3)
  }

  @Test("a spare frame of a root that is no peer is dropped")
  func dropsASpareOfAStranger() async throws {
    let repository = DeviceFramesRepositoryImpl(
      intake: intake, store: storage.deviceStore, peers: directory, ratchet: { fatalError() })

    try await repository.applySpare(
      messageJson: document(.spare, body: try spare().encoded(), from: "did:peer:2.EzStranger"))

    #expect(
      try await storage.deviceStore.spareIn(peerDid: "did:peer:2.EzStranger", ourDid: Self.ours)
        == nil)
  }

  @Test("a devices frame adds the device and starts its session from the bundle it brings")
  func devicesFrameStartsTheSession() async throws {
    let clock = ManualClock(wallMillis: 1_800_000_000_000)
    let us = try RatchetPeer(did: Self.ours, clock: clock, seed: 1, verifier: verifier)
    us.directory.know(Self.ours, Self.root)
    let device = try RatchetPeer(did: Self.phone, clock: clock, seed: 2)
    let bundle = try await device.service.mintBundle(ourDid: device.did)
    let blob = FakeDeviceVerifier.blob(root: Self.root, version: 8)
    verifier.accepts(
      blob,
      as: VerifiedDevices(
        version: 8, rootDid: Self.root, devices: [ListedDevice(did: Self.phone, ik: bundle.ik)],
        tag: "tag-8"))
    let repository = DeviceFramesRepositoryImpl(
      intake: try #require(us.intake), store: us.storage.deviceStore, peers: us.directory,
      ratchet: { us.service })
    let body = DevicesBody(
      list: blob, bundles: [.init(owner: Self.phone, spare: SpareBundle(bundle))])

    try await repository.applyDevices(
      messageJson: document(.devices, body: body.encoded()))

    #expect(try await us.service.hasSession(ourDid: Self.ours, peerDid: Self.phone))
    #expect(try await us.storage.devices.peerDevices(Self.root) == [Self.phone])
  }

  @Test(
    "a devices frame that came through a device, or carries another root's list, changes nothing")
  func devicesFrameIsBoundToItsSender() async throws {
    let repository = DeviceFramesRepositoryImpl(
      intake: intake, store: storage.deviceStore, peers: directory, ratchet: { fatalError() })
    directory.know(Self.ours, "did:peer:2.EzOther")
    let mine = DevicesBody(list: list(3, devices: [Self.phone]), bundles: [])
    let other = DevicesBody(
      list: list(3, devices: [Self.laptop], root: "did:peer:2.EzOther"), bundles: [])

    try await repository.applyDevices(
      messageJson: document(.devices, body: mine.encoded(), via: Self.phone))
    try await repository.applyDevices(messageJson: document(.devices, body: other.encoded()))

    #expect(try await storage.devices.peerDevices(Self.root).isEmpty)
    #expect(try await storage.devices.peerDevices("did:peer:2.EzOther").isEmpty)
  }

  @Test(
    "a DID a devices row claimed goes to the root whose device vouches for it in band, not before")
  func firstClaimGivesWayToTheDevice() async throws {
    let another = "did:peer:2.EzAnother"
    directory.know(Self.ours, another)
    _ = try await intake.apply(list(3, devices: [Self.phone]), ourDid: Self.ours)

    #expect(
      try await intake.apply(list(1, devices: [Self.phone], root: another), ourDid: Self.ours)
        == .refused)
    #expect(try await storage.devices.rootOf(Self.phone) == Self.root)

    let taken = try await intake.apply(
      list(1, devices: [Self.phone], root: another), ourDid: Self.ours, vouchedBy: Self.phone)

    #expect(taken == .applied(removed: []))
    #expect(try await storage.devices.rootOf(Self.phone) == another)
    #expect(
      try await intake.apply(
        list(4, devices: [Self.phone]), ourDid: Self.ours, vouchedBy: Self.phone)
        == .refused)
  }
}
