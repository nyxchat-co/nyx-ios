import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxData

/// The ring tokens the main device gives its linked devices, so that they can call a contact's
/// devices without a root key.
@Suite(.timeLimit(.minutes(1)))
struct RingTokenSyncTests {
  private let storage: TestDatabase
  private let wire = ScriptedControlWire()
  private let outbox: SyncOutbox

  init() async throws {
    storage = try TestDatabase()
    outbox = SyncOutbox(
      store: SyncStore(database: storage.database), devices: storage.deviceStore,
      conversations: storage.conversations, contacts: ContactStore(database: storage.database),
      wire: wire, draw: { $0.lowerBound }, clock: ManualClock(wallMillis: 1_000))
    try await storage.insert(
      conversationRecord(
        id: "chat",
        participants: [
          participant("did:peer:2.EzOurs", "", isCurrentUser: true),
          participant("did:peer:2.EzPeer", "Ana", isCurrentUser: false),
        ]))
    try await storage.listDevices("did:peer:2.EzPeer", ["did:peer:2.EzPeerPhone"])
    try await storage.deviceStore.putOwnDevice(
      OwnDeviceRecord(
        id: "tablet", name: "Tablet", platform: "ios", main: false, linkOurDid: "o",
        linkPeerDid: "p"))
  }

  private let derivations = OSAllocatedUnfairLock(initialState: 0)

  private func sync(main: Bool = true, derive: Bool = true) -> RingTokenSync {
    let derivations = derivations
    return RingTokenSync(
      store: storage.deviceStore, directory: storage.devices,
      roots: OwnRoots(conversations: storage.conversations, groupMembers: storage.groupMembers),
      outbox: outbox,
      derive: { _, callee in
        derivations.withLock { $0 += 1 }
        return derive ? Data(repeating: UInt8(callee.utf8.count), count: 32) : nil
      })
  }

  private var sentText: String { wire.sent.map(\.envelope).joined() }

  @Test("a linked device is given a token for each DID of each contact, once")
  func givesOnce() async throws {
    await sync().give()
    await sync().give()

    #expect(sentText.contains("did:peer:2.EzPeer\""))
    #expect(sentText.contains("did:peer:2.EzPeerPhone"))
    #expect(sentText.components(separatedBy: "\"callee\"").count - 1 == 2)
  }

  @Test("a contact that has just become active is queued for the linked devices, not sent")
  func newContactWaitsForAFrame() async throws {
    await sync().contactActive(conversationId: "chat")

    #expect(wire.sent.isEmpty)
    #expect(try await SyncStore(database: storage.database).pending(deviceId: "tablet").count == 2)

    await outbox.flush()
    #expect(sentText.contains("did:peer:2.EzPeerPhone"))
  }

  @Test("a token is derived once for a DID, and never again after every device has it")
  func derivesOnlyWhatIsOwed() async throws {
    await sync().give()
    let first = derivations.withLock { $0 }
    await sync().give()

    #expect(first == 2)
    #expect(derivations.withLock { $0 } == first)
  }

  @Test("a token that cannot be derived is not given and is tried again later")
  func closedNaviaGivesNothing() async throws {
    await sync(derive: false).give()
    #expect(wire.sent.isEmpty)

    await sync().give()
    #expect(sentText.contains("did:peer:2.EzPeerPhone"))
  }

  @Test("a linked device gives no ring tokens")
  func linkedDeviceGivesNothing() async throws {
    try await storage.deviceStore.putOwnDevice(
      OwnDeviceRecord(
        id: "main", name: "Phone", platform: "android", main: true, linkOurDid: "o2",
        linkPeerDid: "p2"))

    await sync().give()

    #expect(wire.sent.isEmpty)
  }

  @Test("a ring token given to a linked device is kept for its callee")
  func linkedDeviceKeepsTheToken() async throws {
    let gifts = DeviceGifts(store: storage.deviceStore, takeTokens: { _ in })
    let item = RingItems.item(
      RingGift(callee: "did:peer:2.EzPeerPhone", token: Data(repeating: 9, count: 32)))
    guard case .linking(_, let body) = item else { return }

    try await gifts.ring(body)

    #expect(
      try await storage.deviceStore.ringToken(callee: "did:peer:2.EzPeerPhone")
        == Data(repeating: 9, count: 32))
  }

  @Test("a ring token that cannot be kept fails, so the frame that brought it is not acknowledged")
  func ringTokenThatCannotBeKept() async throws {
    let gifts = DeviceGifts(store: storage.deviceStore, takeTokens: { _ in })
    let item = RingItems.item(
      RingGift(callee: "did:peer:2.EzPeerPhone", token: Data(repeating: 9, count: 32)))
    guard case .linking(_, let body) = item else { return }
    try storage.database.close()

    await #expect(throws: NyxDatabaseError.closed) { try await gifts.ring(body) }
  }
}
