import Foundation
import GRDB
import NyxDomain
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxData
@testable import NyxPersistence

/// The main device's end of a link: Cancel, and the three ways a link fails when nothing moves.
@Suite(.timeLimit(.minutes(1)))
struct LinkWatchdogTests {
  private static let nonce = String(repeating: "ab", count: 16)

  private let storage: TestDatabase
  private let wire = ScriptedControlWire()
  private let transport = FakeDeviceLinkTransport()
  private let clock = TestClock()
  private let pending = MemoryPendingLink()
  private let outbox: SyncOutbox
  private let linker: LinkDeviceUseCase

  private struct BigArchive: LinkArchive {
    func createLink(key: [UInt8]) async -> BackupResult<Data> {
      .success(Data(count: LinkItems.chunkBytes * 6))
    }
    func restoreLink(_ archive: Data, key: [UInt8]) async -> BackupResult<BackupSummary> {
      .failed(.io(cause: nil))
    }
    func createHistory(output: any ArchiveByteSink, key: SecretBytes) async -> BackupResult<
      BackupSummary
    > { .failed(.io(cause: nil)) }
    func restoreHistory(
      input: any ArchiveByteSource, key: SecretBytes, onTaken: @Sendable () -> Void
    ) async -> BackupResult<
      BackupSummary
    > { .failed(.io(cause: nil)) }
  }

  init() throws {
    storage = try TestDatabase()
    wire.answer(.unconfirmed)
    outbox = SyncOutbox(
      store: SyncStore(database: storage.database), devices: storage.deviceStore,
      conversations: storage.conversations, contacts: ContactStore(database: storage.database),
      wire: wire, draw: { $0.lowerBound }, clock: ManualClock(wallMillis: 1_000))
    linker = LinkDeviceUseCase(
      env: FakeLinkEnvironment(subscribed: true), transport: transport, store: storage.deviceStore,
      directory: DeviceDirectory(store: storage.deviceStore),
      snapshots: SnapshotSender(archive: BigArchive(), contacts: NoContactRows(), outbox: outbox),
      outbox: outbox,
      roots: OwnRoots(conversations: storage.conversations, groupMembers: storage.groupMembers),
      unlink: unlinkUseCase(storage: storage, outbox: outbox, transport: transport),
      pending: pending, isolated: LinkPairSyncRoutes(), sleeper: clock)
  }

  /// At Maximum a chat's item leaves only on a mailbox of that chat, which a new device has not made
  /// yet.
  private struct NoMailboxYet: SyncRoutes {
    func isIsolated(_ ourDid: String) async -> Bool { false }
    func isMailbox(_ ourDid: String) async -> Bool { false }
    func isolatedDid(ofConversation conversationId: String) async throws -> String? { nil }
    func perConversation() async -> Bool { true }
    func pair(of device: OwnDeviceRecord, conversationId: String) async throws -> (
      our: String, peer: String
    )? { nil }
    func conversation(from: String, to: String) async -> String? { nil }
    func conversation(ofPeer peerDid: String) async -> String? { nil }
  }

  private var code: LinkCode {
    LinkCode(
      did: "did:peer:new", nonce: Self.nonce, level: .standard, platform: "ios",
      keys: InviteKeys(
        ik: Data(repeating: 1, count: 32), otk: Data(repeating: 2, count: 32), caps: 1,
        kh: Data(repeating: 3, count: 32)))
  }

  private func linkAndAccept() async {
    _ = await linker.link(code)
    await linker.accepted(
      peerDid: "did:peer:new", LinkAcceptBody(nonce: Self.nonce, name: "Desk", platform: "ios"))
  }

  /// Lets `seconds` of virtual time pass, one poll at a time.
  private func pass(_ seconds: Int) async {
    for _ in 0..<(seconds / 5) {
      guard await clock.waitForSleepers(1, timeout: .seconds(2)) else { return }
      clock.advance(by: .seconds(5))
    }
    _ = await clock.waitForSleepers(1, timeout: .milliseconds(500))
  }

  private func owed() async -> Int { await outbox.owedCount(deviceId: Self.nonce) ?? -1 }

  @Test("Cancel drops the pair, retires its DID and stops the snapshot")
  func cancelCleansUp() async throws {
    #expect(await linker.link(code) == .linked)
    #expect(linker.stage.value == .waiting)

    await linker.cancel()
    await linker.accepted(
      peerDid: "did:peer:new", LinkAcceptBody(nonce: Self.nonce, name: "Desk", platform: "ios"))

    #expect(try await storage.deviceStore.ownDevices().isEmpty)
    #expect(linker.stage.value == .idle)
    #expect(transport.retired == ["did:peer:new"])
    #expect(await owed() == 0)
  }

  @Test("no accept within the accept window fails the link and undoes it")
  func acceptTimesOut() async throws {
    _ = await linker.link(code)

    await pass(125)

    #expect(await waitUntil { linker.stage.value == .failed })
    #expect(try await storage.deviceStore.ownDevices().isEmpty)
    #expect(transport.retired == ["did:peer:new"])
  }

  @Test("a snapshot that stops leaving fails the link")
  func snapshotStalls() async throws {
    await linkAndAccept()
    #expect(linker.stage.value == .sending)
    // The level, then the snapshot
    #expect(await owed() == 7)

    await pass(100)

    #expect(await waitUntil { linker.stage.value == .failed })
    #expect(try await storage.deviceStore.ownDevices().isEmpty)
    #expect(await owed() == 0)
  }

  @Test("a snapshot that keeps moving is not cut off, however long it takes")
  func snapshotMoves() async throws {
    await linkAndAccept()
    let sync = SyncStore(database: storage.database)

    for _ in 0..<5 {
      await pass(60)
      let next = try await sync.pending(deviceId: Self.nonce).prefix(1).compactMap(\.id)
      try await sync.remove(ids: Array(next))
    }
    await pass(10)

    #expect(linker.stage.value == .sending)
    #expect(try await storage.deviceStore.ownDevices().count == 1)
  }

  private func givenAChat() async throws {
    try await storage.insert(
      conversationRecord(
        id: "c1",
        participants: [
          participant("did:peer:2.EzRoot", "Me", isCurrentUser: true),
          participant("did:peer:2.EzAna", "Ana", isCurrentUser: false),
        ]))
  }

  @Test("the link ends once the new device reports its first DID")
  func readyEndsTheLink() async throws {
    try await givenAChat()
    await linkAndAccept()
    try await SyncStore(database: storage.database).clear(deviceId: Self.nonce)

    await pass(10)
    #expect(linker.stage.value == .settling)
    await linker.deviceReady(Self.nonce)
    await pass(10)

    #expect(await waitUntil { linker.stage.value == .idle })
    #expect(try await storage.deviceStore.ownDevices().count == 1)
  }

  @Test("a Maximum device is not waited on for a first DID, whatever the phone's own level is")
  func maximumJoinerIsNotWaitedOn() async throws {
    try await givenAChat()
    let maximum = LinkCode(
      did: code.did, nonce: code.nonce, level: .maximum, platform: code.platform, keys: code.keys)
    _ = await linker.link(maximum)
    await linker.accepted(
      peerDid: "did:peer:new", LinkAcceptBody(nonce: Self.nonce, name: "Desk", platform: "ios"))
    try await SyncStore(database: storage.database).clear(deviceId: Self.nonce)

    await pass(10)

    #expect(await waitUntil { linker.stage.value == .idle })
    #expect(try await storage.deviceStore.ownDevices().count == 1)
  }

  @Test("an undone link tells the new device to leave over the pair")
  func undoSendsUnlink() async throws {
    await linkAndAccept()

    await linker.cancel()

    #expect(transport.sentEnvelopes.last?.contains("unlink") == true)
  }

  @Test("a new device that never reports ready fails the link")
  func neverReady() async throws {
    try await givenAChat()
    await linkAndAccept()
    try await SyncStore(database: storage.database).clear(deviceId: Self.nonce)

    await pass(Int(LinkCodec.readyTimeout.wholeSeconds) - 10)
    #expect(linker.stage.value == .settling)
    await pass(20)

    #expect(await waitUntil { linker.stage.value == .failed })
    #expect(try await storage.deviceStore.ownDevices().isEmpty)
  }

  @Test("at Maximum an item of a chat that cannot leave yet does not hold the link in sending")
  func chatItemsDoNotStallTheLink() async throws {
    try await givenAChat()
    let maximum = SyncOutbox(
      store: SyncStore(database: storage.database), devices: storage.deviceStore,
      conversations: storage.conversations, contacts: ContactStore(database: storage.database),
      wire: wire, draw: { $0.lowerBound }, routes: NoMailboxYet(),
      clock: ManualClock(wallMillis: 1_000))
    let use = LinkDeviceUseCase(
      env: FakeLinkEnvironment(subscribed: true), transport: transport, store: storage.deviceStore,
      directory: DeviceDirectory(store: storage.deviceStore),
      snapshots: SnapshotSender(archive: BigArchive(), contacts: NoContactRows(), outbox: maximum),
      outbox: maximum,
      roots: OwnRoots(conversations: storage.conversations, groupMembers: storage.groupMembers),
      unlink: unlinkUseCase(storage: storage, outbox: maximum, transport: transport),
      pending: MemoryPendingLink(), isolated: LinkPairSyncRoutes(), sleeper: clock)
    _ = await use.link(code)
    await use.accepted(
      peerDid: "did:peer:new", LinkAcceptBody(nonce: Self.nonce, name: "Desk", platform: "ios"))
    await maximum.read(conversationId: "c1", until: 5, wireIds: [])
    let sync = SyncStore(database: storage.database)
    let snapshot = try await sync.pending(deviceId: Self.nonce).filter { $0.conversationId == nil }
    try await sync.remove(ids: snapshot.compactMap(\.id))

    await pass(10)

    #expect(use.stage.value == .settling)
    #expect(try await sync.pending(deviceId: Self.nonce).count == 1)
  }

  @Test("Cancel on a link whose device answered owes it the unlink")
  func undoOwesTheUnlink() async throws {
    try await givenAChat()
    await linkAndAccept()
    transport.sendResult = .unconfirmed

    await linker.cancel()

    #expect(try await storage.deviceStore.ownDevice(id: Self.nonce) == nil)
    #expect(try await storage.deviceStore.owedUnlinks().map(\.id) == [Self.nonce])
    #expect(transport.retired.isEmpty)
  }

  @Test("an erase forgets the link under way: nothing of it is cancelled after")
  func eraseForgetsTheLink() async throws {
    await linkAndAccept()

    await linker.forget()
    await linker.cancel()

    #expect(linker.stage.value == .idle)
    #expect(try await storage.deviceStore.ownDevice(id: Self.nonce) != nil, "the wipe takes it")
    #expect(try await storage.deviceStore.owedUnlinks().isEmpty)
  }

  @Test("a queue that cannot be read is not taken as sent")
  func unreadableQueueIsNotSent() async throws {
    await linkAndAccept()
    #expect(linker.stage.value == .sending)

    try await storage.database.write { try $0.execute(sql: "DROP TABLE sync_outbox") }
    await pass(15)

    #expect(linker.stage.value == .sending)
  }

  /// The process after the one `linker` ran in: it has the database and the mark, and no link.
  private func nextProcess() -> LinkDeviceUseCase {
    LinkDeviceUseCase(
      env: FakeLinkEnvironment(subscribed: true), transport: transport, store: storage.deviceStore,
      directory: DeviceDirectory(store: storage.deviceStore),
      snapshots: SnapshotSender(archive: BigArchive(), contacts: NoContactRows(), outbox: outbox),
      outbox: outbox,
      roots: OwnRoots(conversations: storage.conversations, groupMembers: storage.groupMembers),
      unlink: unlinkUseCase(storage: storage, outbox: outbox, transport: transport),
      pending: pending, isolated: LinkPairSyncRoutes(), sleeper: TestClock())
  }

  private func listTheNewDevice() async throws {
    try await storage.deviceStore.putThisDevice(
      DeviceRecord(
        rootDid: "did:peer:2.EzRoot", deviceDid: "did:mb:joiner", ik: Data(repeating: 4, count: 32),
        ownerDeviceId: Self.nonce))
  }

  /// Where the process of a link ended.
  enum Died: CaseIterable {
    case beforeTheAccept, snapshotQueued, deviceListed
  }

  @Test("the next process ends the link the one before began", arguments: Died.allCases)
  func takesUpALink(_ died: Died) async throws {
    try await givenAChat()
    if died == .beforeTheAccept {
      _ = await linker.link(code)
    } else {
      await linkAndAccept()
    }
    if died == .deviceListed { try await listTheNewDevice() }
    let next = nextProcess()

    await next.resume()

    let devices = try await storage.deviceStore.ownDevices().map(\.id)
    switch died {
    case .beforeTheAccept:
      // Its snapshot can never leave whole
      #expect(devices.isEmpty)
      #expect(try pending.get() == nil)
    case .snapshotQueued:
      #expect(devices == [Self.nonce])
      #expect(next.stage.value == .sending)
      #expect(try pending.get()?.sent == true)
    case .deviceListed:
      #expect(devices == [Self.nonce])
      #expect(next.stage.value == .idle)
      #expect(try pending.get() == nil)
    }
  }

  @Test("a device that is on a list is linked: Cancel does not remove it")
  func cancelKeepsAListedDevice() async throws {
    try await givenAChat()
    await linkAndAccept()
    try await listTheNewDevice()

    await linker.cancel()

    #expect(try await storage.deviceStore.ownDevices().map(\.id) == [Self.nonce])
    #expect(try await storage.deviceStore.devices(ownedBy: Self.nonce).count == 1)
    #expect(linker.stage.value == .idle)
    #expect(try pending.get() == nil)
  }

  @Test("a device that says it left ends the link it was made by")
  func leftEndsTheLink() async throws {
    await linkAndAccept()

    await linker.left(deviceId: Self.nonce)

    #expect(linker.stage.value == .failed)
    #expect(try pending.get() == nil)
  }

  @Test("a pending pair that no running link owns is dropped, and a named one stays")
  func staleIsDropped() async throws {
    try await storage.deviceStore.putOwnDevice(
      OwnDeviceRecord(
        id: "left", name: "", platform: "ios", main: false, linkOurDid: "did:peer:old",
        linkPeerDid: "did:peer:gone"))
    try await storage.deviceStore.putOwnDevice(
      OwnDeviceRecord(
        id: "named", name: "Desk", platform: "ios", main: false, linkOurDid: "a", linkPeerDid: "b"))

    await linker.dropStale()

    #expect(try await storage.deviceStore.ownDevices().map(\.id) == ["named"])
    #expect(linker.stage.value == .idle)
    #expect(transport.retired == ["did:peer:gone"])
  }
}
