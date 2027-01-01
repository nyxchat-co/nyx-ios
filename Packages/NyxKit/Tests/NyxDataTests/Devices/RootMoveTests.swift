import Foundation
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxData
@testable import NyxPersistence

/// A root that moves to a new DID with `did-rebind` (navia's `docs/protocol.md`, 7.6): the list
/// signed under the new root, the devices that follow it on the main device and on a linked one, and
/// the mailbox each linked device makes for a chat at Maximum.
@Suite(.timeLimit(.minutes(1)))
struct RootMoveTests {
  private static let old = "did:peer:2.EzRootOld"
  private static let new = "did:peer:2.EzRootNew"
  private static let phone = "did:mb:phone"
  private static let ik = Data(repeating: 4, count: 32)

  private let db: TestDatabase
  private let wire = ScriptedControlWire()
  private let signer = CountingSigner()
  private let outbox: SyncOutbox
  private let lists: OwnDeviceLists

  init() async throws {
    db = try TestDatabase()
    outbox = SyncOutbox(
      store: SyncStore(database: db.database), devices: db.deviceStore,
      conversations: db.conversations, contacts: db.contacts, wire: wire, draw: { $0.lowerBound },
      clock: ManualClock(wallMillis: 10_000))
    lists = OwnDeviceLists(
      store: db.deviceStore,
      roots: OwnRoots(conversations: db.conversations, groupMembers: db.groupMembers),
      signer: signer, outbox: outbox, oweList: { _, _, _, _ in }, spares: { _, _ in nil },
      usedLocally: { _ in false }, forgetDevice: { _ in }, isMailbox: { _ in false },
      isMaximum: { false }, transaction: GRDBTransactionRunner(database: db.database))
  }

  /// The main device, its linked tablet and the tablet's DID under the old root.
  private func givenALinkedDevice() async throws {
    try await db.deviceStore.putOwnDevice(
      OwnDeviceRecord(
        id: "d1", name: "Tablet", platform: "ios", main: false, linkOurDid: "l-ours",
        linkPeerDid: "l-peer"))
    try await db.deviceStore.putThisDevice(
      DeviceRecord(rootDid: Self.old, deviceDid: Self.phone, ik: Self.ik, ownerDeviceId: "d1"))
    try await db.deviceStore.putList(
      DeviceListRecord(rootDid: Self.old, own: true, version: 9, tag: "old", blob: Data([9])))
  }

  // MARK: - The main device

  @Test("the list for a rebind is signed once under the new root, for the devices of the old")
  func listIsSignedOnce() async throws {
    try await givenALinkedDevice()

    let first = try await lists.listFor(old: Self.old, new: Self.new)
    let again = try await lists.listFor(old: Self.old, new: Self.new)

    #expect(first != nil && first == again)
    #expect(signer.signed == [Self.new + " " + Self.phone])
  }

  @Test("an account with no linked device signs no list")
  func noListWithoutDevices() async throws {
    #expect(try await lists.listFor(old: Self.old, new: Self.new) == nil)
    #expect(signer.signed.isEmpty)
  }

  @Test("a confirmed move files the devices under the new root and sends the linked ones its list")
  func movedFollowsTheRoot() async throws {
    try await givenALinkedDevice()
    _ = try await lists.listFor(old: Self.old, new: Self.new)

    try await lists.moved(old: Self.old, new: Self.new)
    try await lists.sendMoved()

    #expect(try await db.deviceStore.linkedDevices(of: Self.new).map(\.deviceDid) == [Self.phone])
    #expect(try await db.deviceStore.list(root: Self.old) == nil)
    // Below Maximum it goes at once
    let sent = wire.sent.map(\.envelope)
    #expect(sent.count == 1 && sent.allSatisfy { $0.contains("lists") && $0.contains(Self.new) })
  }

  @Test("a rebind given up takes the list signed for it away")
  func droppedForgetsTheList() async throws {
    try await givenALinkedDevice()
    _ = try await lists.listFor(old: Self.old, new: Self.new)

    try await lists.dropped(new: Self.new)

    #expect(try await db.deviceStore.list(root: Self.new) == nil)
    #expect(try await db.deviceStore.list(root: Self.old) != nil)
  }

  // MARK: - A linked device

  private func linkedMove(
    settleAdmin: @escaping @Sendable (String) async -> Void = { _ in }
  ) -> LinkedRootMove {
    LinkedRootMove(
      store: db.deviceStore, conversations: db.conversations, messages: db.messages,
      groupMembers: db.groupMembers, transaction: GRDBTransactionRunner(database: db.database),
      rosterLock: AsyncLock(), settleAdmin: settleAdmin)
  }

  private func givenOurDirectChat() async throws {
    try await db.deviceStore.putThisDevice(
      DeviceRecord(
        rootDid: Self.old, deviceDid: Self.phone, ik: Self.ik, thisDevice: true))
    try await db.deviceStore.putList(
      DeviceListRecord(rootDid: Self.old, own: true, version: 9, tag: "old", blob: Data([9])))
    try await db.insert(
      conversationRecord(
        id: "c1",
        participants: [
          participant(Self.old, "Me", isCurrentUser: true),
          participant("did:peer:2.EzAna", "Ana", isCurrentUser: false),
        ]))
    try await db.store(message("m1", in: "c1", from: Self.old, at: 5, status: .sent))
  }

  @Test("a linked device files its DID, the list, the chat and what we wrote under the new root")
  func linkedDeviceFollowsADirectChat() async throws {
    try await givenOurDirectChat()

    try await linkedMove().move(old: Self.old, new: Self.new)

    #expect(try await db.deviceStore.thisDevice(root: Self.new) == Self.phone)
    #expect(try await db.deviceStore.list(root: Self.old) == nil)
    let participants = try await db.conversations.getConversationById("c1")
      .map { ConversationMapper.toDomainModel($0) }?.participants
    #expect(participants?.first(where: \.isCurrentUser)?.userId == Self.new)
    #expect(try await db.messages.getMessageById("m1")?.senderId == Self.new)
  }

  @Test("a linked device moves our DID in a group, folding the roster row that already names it")
  func linkedDeviceFollowsAGroup() async throws {
    try await db.deviceStore.putThisDevice(
      DeviceRecord(rootDid: Self.old, deviceDid: Self.phone, ik: Self.ik, thisDevice: true))
    try await db.insert(
      conversationRecord(
        id: "g1", type: .group, name: "Crew",
        participants: [participant(Self.old, "Me", isCurrentUser: true)]))
    for member in [
      GroupMemberRecord(
        groupId: "g1", groupDid: Self.old, displayName: "Me", isSelf: true, addedAt: 0),
      GroupMemberRecord(
        groupId: "g1", groupDid: "did:peer:2.EzAna", displayName: "Ana", addedAt: 0),
      GroupMemberRecord(groupId: "g1", groupDid: Self.new, displayName: "Me", addedAt: 0),
    ] {
      _ = try await db.groupMembers.insertMember(member)
    }

    let settled = OSAllocatedUnfairLock(initialState: [String]())
    try await linkedMove(settleAdmin: { id in settled.withLock { $0.append(id) } })
      .move(old: Self.old, new: Self.new)

    #expect(settled.withLock { $0 } == ["g1"])
    #expect(try await db.groupMembers.getOurGroupDid(groupId: "g1") == Self.new)
    let rows = try await db.groupMembers.findAllRowsByGroupDid(Self.new)
    #expect(rows.count == 1 && rows[0].isSelf)
    #expect(try await db.groupMembers.getOtherMemberDids(groupId: "g1") == ["did:peer:2.EzAna"])
    let participants = try await db.conversations.getConversationById("g1")
      .map { ConversationMapper.toDomainModel($0) }?.participants
    #expect(participants?.first(where: \.isCurrentUser)?.userId == Self.new)
  }

  @Test(
    "a list that names our device DID under another root is that root's move: the device follows")
  func listsMoveTheRoot() async throws {
    try await givenOurDirectChat()
    let join = JoinRig(
      db: db, outbox: outbox, transport: StillTransport(), env: StillEnvironment(),
      archive: StillArchive(), signer: signer, rootMover: linkedMove()
    ).join
    await join.onLists(
      OwnLists(
        lists: [OwnList(root: Self.new, blob: signer.blob(root: Self.new, devices: [Self.phone]))],
        spares: []))

    #expect(try await db.deviceStore.thisDevice(root: Self.new) == Self.phone)
    #expect(try await db.deviceStore.list(root: Self.new)?.own == true)
    #expect(try await db.deviceStore.list(root: Self.old) == nil)
  }

  @Test("a newer list that names our DID no more ends it, and the DID is closed")
  func listDropsTheDid() async throws {
    try await db.deviceStore.putThisDevice(
      DeviceRecord(rootDid: Self.old, deviceDid: Self.phone, ik: Self.ik, thisDevice: true))
    try await db.deviceStore.putList(
      DeviceListRecord(
        rootDid: Self.old, own: true, version: 0, tag: "old",
        blob: signer.blob(root: Self.old, devices: [Self.phone])))
    let transport = StillTransport()
    let join = JoinRig(
      db: db, outbox: outbox, transport: transport, env: StillEnvironment(),
      archive: StillArchive(), signer: signer, rootMover: linkedMove()
    ).join

    await join.onLists(
      OwnLists(
        lists: [OwnList(root: Self.old, blob: signer.blob(root: Self.old, devices: []))],
        spares: []))

    #expect(try await db.deviceStore.thisDevice(root: Self.old) == nil)
    #expect(transport.discarded == [Self.phone])
  }

  // MARK: - The mailbox of a chat

  @Test("a linked device makes one DID a pass for the chat it is for, and says what is left")
  func mintsOneAtATime() async throws {
    try await db.deviceStore.putOwnDevice(
      OwnDeviceRecord(
        id: "main", name: "Phone", platform: "ios", main: true, linkOurDid: "l-ours",
        linkPeerDid: "l-peer"))
    for (id, root) in [("c1", "did:peer:2.EzRoot1"), ("c2", "did:peer:2.EzRoot2")] {
      try await db.insert(
        conversationRecord(
          id: id,
          participants: [
            participant(root, "Me", isCurrentUser: true),
            participant("did:peer:2.Ez\(id)", "Ana", isCurrentUser: false),
          ]))
    }
    let transport = StillTransport()
    let minter = DeviceMinter(
      roots: OwnRoots(conversations: db.conversations, groupMembers: db.groupMembers),
      transport: transport, store: db.deviceStore, outbox: outbox, directory: db.devices,
      closer: FakeCloser(),
      anonymity: FixedAnonymity(isOn: false), levelChosen: { true }, isMailbox: { _ in true })

    #expect(try await minter.pending() == 2)
    #expect(try await minter.mintAll(limit: 1) == 1)

    #expect(try await minter.pending() == 1)
    #expect(transport.conversations.count == 1)
    #expect(try await db.deviceStore.thisDevices().count == 1)
  }

  @Test(
    "at Maximum a pass makes one mailbox, whether the level was there or came during it",
    arguments: [true, false])
  func maximumEndsThePass(fromTheStart: Bool) async throws {
    try await db.deviceStore.putOwnDevice(
      OwnDeviceRecord(
        id: "main", name: "Phone", platform: "ios", main: true, linkOurDid: "l-ours",
        linkPeerDid: "l-peer"))
    for (id, root) in [("c1", "did:peer:2.EzRoot1"), ("c2", "did:peer:2.EzRoot2")] {
      try await db.insert(
        conversationRecord(
          id: id,
          participants: [
            participant(root, "Me", isCurrentUser: true),
            participant("did:peer:2.Ez\(id)", "Ana", isCurrentUser: false),
          ]))
    }
    // Both made after the link: at Maximum only such a chat gets a mailbox
    try await db.database.write { database in
      for id in ["c1", "c2"] {
        try database.execute(
          sql: "INSERT INTO sync_revs (key, rev) VALUES (?, 1)",
          arguments: [DeviceStore.newChatPrefix + id])
      }
    }
    let anonymity = FlippableAnonymity(isOn: fromTheStart)
    let transport = StillTransport(onMint: { anonymity.isOn = true })
    let minter = DeviceMinter(
      roots: OwnRoots(conversations: db.conversations, groupMembers: db.groupMembers),
      transport: transport, store: db.deviceStore, outbox: outbox, directory: db.devices,
      closer: FakeCloser(),
      anonymity: anonymity, levelChosen: { true }, isMailbox: { _ in true })

    #expect(try await minter.mintAll() == 1)

    #expect(transport.conversations.count == 1)
    #expect(try await minter.pending() == 1)
  }

  @Test("the main device has no DID of its own to make")
  func mainDeviceMintsNothing() async throws {
    let minter = DeviceMinter(
      roots: OwnRoots(conversations: db.conversations, groupMembers: db.groupMembers),
      transport: StillTransport(), store: db.deviceStore, outbox: outbox, directory: db.devices,
      closer: FakeCloser(),
      anonymity: FixedAnonymity(isOn: false), levelChosen: { true }, isMailbox: { _ in true })

    #expect(try await minter.pending() == 0)
  }
}

private final class CountingSigner: ListSigner {
  private let log = OSAllocatedUnfairLock(initialState: [String]())

  var signed: [String] { log.withLock { $0 } }

  func blob(root: String, devices: [String]) -> Data {
    var bytes = Array("NYXD".utf8) + [0x01, 0, 0, 0, 1]
    let did = Array(root.utf8)
    bytes += [UInt8(did.count >> 8), UInt8(did.count & 0xFF)] + did + [UInt8(devices.count)]
    for device in devices {
      let id = Array(device.utf8)
      bytes +=
        [UInt8(id.count >> 8), UInt8(id.count & 0xFF)] + id + [UInt8](repeating: 4, count: 32)
    }
    return Data(bytes + [UInt8](repeating: 0, count: 64))
  }

  func sign(root: String, version: UInt32, devices: [(did: String, ik: Data)]) async throws
    -> SignedList
  {
    log.withLock { $0.append(root + " " + devices.map(\.did).joined(separator: ",")) }
    return SignedList(blob: blob(root: root, devices: devices.map(\.did)), tag: "tag")
  }

  func tag(of blob: Data) async throws -> String { "tag" }
}

private final class StillTransport: DeviceLinkTransport {
  private let made = OSAllocatedUnfairLock(initialState: [String]())
  private let onMint: @Sendable () -> Void

  init(onMint: @escaping @Sendable () -> Void = {}) {
    self.onMint = onMint
  }

  var conversations: [String] { made.withLock { $0 } }

  func mintLinkDid() async -> String? { nil }
  func advertiseLink(_ did: String) async -> Bool { true }
  func mintLinkBundle(ourDid: String) async -> PeerBundle? { nil }
  func deviceDidsKept(_ dids: [String]) {}
  private let gone = OSAllocatedUnfairLock(initialState: [String]())
  var discarded: [String] { gone.withLock { $0 } }
  func discardDeviceDid(_ did: String) async { gone.withLock { $0.append(did) } }
  func mintDeviceDid(conversation: String) async -> String? {
    onMint()
    return made.withLock {
      $0.append(conversation)
      return "did:mb:device-\($0.count)"
    }
  }
  func mintBundle(ourDid: String) async -> PeerBundle? { testInviterBundle }
  func startSession(ourDid: String, peerDid: String, keys: InviteKeys) async -> Bool { true }
  func send(envelope: String, ourDid: String, peerDid: String) async -> WireResult { .acked }
  func retire(ourDid: String, peerDid: String) async {}
}

private struct StillEnvironment: LinkEnvironment {
  func level() async -> PrivacyLevel { .standard }
  func subscribed() async -> Bool { true }
  func deviceName() -> String { "Tablet" }
  func platform() -> String { "ios" }
}

private struct StillArchive: LinkArchive {
  func createLink(key: [UInt8]) async -> BackupResult<Data> { .failed(.io(cause: nil)) }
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
