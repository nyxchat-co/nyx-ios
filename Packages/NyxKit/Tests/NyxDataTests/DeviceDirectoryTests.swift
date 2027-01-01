import Foundation
import NyxFoundation
import Testing

@testable import NyxData
@testable import NyxPersistence

/// `DeviceDirectory`: a device DID maps to its root, a retired or unknown DID to itself, and the
/// main role follows the own-devices table.
@Suite(.timeLimit(.minutes(1)))
struct DeviceDirectoryTests {
  private let storage: TestDatabase

  init() throws {
    storage = try TestDatabase()
  }

  private func apply(_ root: String, version: Int64, own: Bool = false, devices: [String])
    async throws
  {
    let rows = devices.map {
      DeviceRecord(rootDid: root, deviceDid: $0, ik: Data(repeating: 1, count: 32), thisDevice: own)
    }
    _ = try await storage.deviceStore.apply(
      DeviceListRecord(rootDid: root, own: own, version: version, tag: "t\(version)", blob: Data()),
      devices: rows, now: version)
  }

  @Test("a listed device maps to its root, any other DID and a retired device to itself")
  func rootOf() async throws {
    try await apply("did:peer:2.a", version: 1, devices: ["did:peer:2.a2"])
    let directory = storage.devices

    #expect(try await directory.rootOf("did:peer:2.a2") == "did:peer:2.a")
    #expect(try await directory.rootOf("did:peer:2.a") == "did:peer:2.a")
    #expect(try await directory.rootOf("did:peer:2.stranger") == "did:peer:2.stranger")
    #expect(try await directory.peerDevices("did:peer:2.a") == ["did:peer:2.a2"])

    try await apply("did:peer:2.a", version: 2, devices: [])

    #expect(try await directory.rootOf("did:peer:2.a2") == "did:peer:2.a2")
    #expect(try await directory.isRetired("did:peer:2.a2"))
    #expect(try await directory.peerDevices("did:peer:2.a").isEmpty)
  }

  @Test("a root asked about stays itself, whoever's list names it as a device")
  func aRootStaysItself() async throws {
    try await apply(
      "did:peer:2.a", version: 1, devices: ["did:peer:2.a2", "did:peer:2.b"])

    let targets = try await storage.devices.fanOut(["did:peer:2.a", "did:peer:2.b"])

    #expect(
      targets.map { [$0.did, $0.root] } == [
        ["did:peer:2.a", "did:peer:2.a"], ["did:peer:2.a2", "did:peer:2.a"],
        ["did:peer:2.b", "did:peer:2.b"],
      ])
  }

  @Test("a peer's device the mediator calls closed is left out until its root's list is applied")
  func aClosedDevice() async throws {
    try await apply("did:peer:2.a", version: 1, devices: ["did:peer:2.a2", "did:peer:2.a3"])
    let directory = storage.devices

    await directory.closed("did:peer:2.a2")

    #expect(try await directory.rootOf("did:peer:2.a2") == "did:peer:2.a2")
    #expect(try await directory.isRetired("did:peer:2.a2"))
    #expect(try await directory.peerDevices("did:peer:2.a") == ["did:peer:2.a3"])
    #expect(
      try await directory.fanOut(["did:peer:2.a"]).map(\.did)
        == ["did:peer:2.a", "did:peer:2.a3"])

    try await storage.deviceStore.forgetClosed(root: "did:peer:2.a")

    #expect(try await directory.rootOf("did:peer:2.a2") == "did:peer:2.a")
    #expect(try await !directory.isRetired("did:peer:2.a2"))
    #expect(try await directory.peerDevices("did:peer:2.a") == ["did:peer:2.a2", "did:peer:2.a3"])
  }

  @Test("a closed answer marks no root and no device of our own")
  func closedMarksPeerDevicesOnly() async throws {
    try await apply("did:peer:2.a", version: 1, devices: ["did:peer:2.a2"])
    try await apply("did:peer:2.me", version: 1, own: true, devices: ["did:peer:2.me-linked"])
    try await apply("did:peer:2.other", version: 1, devices: ["did:peer:2.other"])
    let directory = storage.devices

    let never = [
      "did:peer:2.a", "did:peer:2.stranger", "did:peer:2.me-linked", "did:peer:2.other",
    ]
    for did in never { await directory.closed(did) }

    for did in never { #expect(try await !directory.isRetired(did), "\(did)") }
    #expect(try await storage.deviceStore.closedDids().isEmpty)
  }

  @Test("our device DID is the root on the main device and the linked DID on a linked one")
  func ourDeviceDid() async throws {
    #expect(try await storage.devices.ourDeviceDid("did:peer:2.me") == "did:peer:2.me")

    try await apply("did:peer:2.me", version: 1, own: true, devices: ["did:peer:2.me-linked"])

    #expect(try await storage.devices.ourDeviceDid("did:peer:2.me") == "did:peer:2.me-linked")
  }

  @Test("a linked device speaks as its own DID of a root, and never as the root itself")
  func speakingDid() async throws {
    let directory = storage.devices
    #expect(try await directory.speakingDid("did:peer:2.me") == "did:peer:2.me")
    try await storage.deviceStore.putOwnDevice(
      OwnDeviceRecord(
        id: "d1", name: "Phone", platform: "ios", main: true, linkOurDid: "did:peer:2.l1",
        linkPeerDid: "did:peer:2.l2"))
    try await apply("did:peer:2.me", version: 1, own: true, devices: ["did:peer:2.me-linked"])
    #expect(try await directory.speakingDid("did:peer:2.me") == "did:peer:2.me-linked")

    // The main device moved the root: nothing is left under the old one
    try await storage.deviceStore.moveRoot(from: "did:peer:2.me", to: "did:peer:2.moved")

    #expect(try await directory.speakingDid("did:peer:2.me") == nil)
    #expect(try await directory.speakingDid("did:peer:2.moved") == "did:peer:2.me-linked")
  }

  @Test("a device is the main one unless an own device says it is the main")
  func isMain() async throws {
    #expect(try await storage.devices.isMain())

    try await storage.deviceStore.putOwnDevice(
      OwnDeviceRecord(
        id: "d1", name: "Phone", platform: "ios", main: true, linkOurDid: "did:peer:2.l1",
        linkPeerDid: "did:peer:2.l2"))

    #expect(try await !storage.devices.isMain())
  }

  @Test("a device linked by an older app drops its pair secrets, and a main device keeps its own")
  func pairSecretsOfALinkedDevice() async throws {
    var chat = conversationRecord(id: "chat", status: .active, name: "Contact", participants: [])
    chat.pairSecret = "secret"
    try await storage.insert(chat)
    let pairSecrets = LinkedPairSecrets(
      directory: storage.devices, conversations: storage.conversations)

    await pairSecrets.forget()
    #expect(try await storage.conversations.getConversationById("chat")?.pairSecret == "secret")

    try await storage.deviceStore.putOwnDevice(
      OwnDeviceRecord(
        id: "d1", name: "Phone", platform: "ios", main: true, linkOurDid: "did:peer:2.l1",
        linkPeerDid: "did:peer:2.l2"))
    await pairSecrets.forget()
    #expect(try await storage.conversations.getConversationById("chat")?.pairSecret == nil)
  }

  @Test("a link code takes the first frame for ten minutes, then its pending pair is gone")
  func linkCodeExpires() async throws {
    let clock = ManualClock(wallMillis: 1_000_000)
    let directory = DeviceDirectory(store: storage.deviceStore, clock: clock)
    try await storage.deviceStore.putOwnDevice(
      OwnDeviceRecord(
        id: "n1", name: "", platform: "", main: true, linkOurDid: "did:peer:2.l1",
        linkPeerDid: ""))
    try await storage.deviceStore.markCodeShown(id: "n1", at: clock.currentTimeMillis)

    clock.advance(by: .seconds(599))
    #expect(try await directory.isLinkPair(ourDid: "did:peer:2.l1", peerDid: "did:peer:2.any"))

    clock.advance(by: .seconds(2))
    #expect(try await !directory.isLinkPair(ourDid: "did:peer:2.l1", peerDid: "did:peer:2.any"))
    #expect(try await storage.deviceStore.pendingJoin(ourLinkDid: "did:peer:2.l1") == nil)
  }
}
