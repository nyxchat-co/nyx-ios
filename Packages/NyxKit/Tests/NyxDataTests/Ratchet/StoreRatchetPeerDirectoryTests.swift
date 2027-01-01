import Foundation
import GRDB
import NyxDomain
import NyxFoundation
import NyxLogicTestSupport
import NyxPersistence
import NyxProtocol
import NyxSecurity
import NyxTestSupport
import Testing

@testable import NyxData
@testable import NyxPersistence

/// `StoreRatchetPeerDirectory.haveUntil()`: the `have_until` of a restore is the reach of the
/// archive that was restored, recorded once (`RestoredHistory`), and no live value that later
/// sends and receipts advance: nyx-android's `RoomRatchetPeerDirectory` after e7b37cf.
@Suite(.timeLimit(.minutes(1)))
struct StoreRatchetPeerDirectoryTests {
  private let storage: TestDatabase

  init() throws {
    storage = try TestDatabase()
  }

  private func directory(_ history: FixedRestoredHistory) -> StoreRatchetPeerDirectory {
    StoreRatchetPeerDirectory(
      conversationStore: storage.conversations, groupMemberStore: storage.groupMembers,
      groupInviteStore: GroupInviteStore(database: storage.database),
      messageStore: MessageStore(database: storage.database), contactStore: storage.contacts,
      deviceStore: storage.deviceStore, history: history, devices: storage.devices)
  }

  /// Our row of a group Bob handed to us, which we joined through Carol, and `creator`'s group,
  /// which we made; Dave was removed from both.
  private func givenGroups() async throws {
    let groups = [
      ("handed", "did:key:zOurs", Optional("did:key:zCarol")),
      ("creator", "did:key:zOursToo", nil),
    ]
    for (group, ours, addedBy) in groups {
      for record in [
        GroupMemberRecord(
          groupId: group, groupDid: ours, displayName: "Me", isSelf: true, addedAt: 1,
          addedByDid: addedBy, adminDid: ours),
        GroupMemberRecord(
          groupId: group, groupDid: "did:key:z\(group)Bob", displayName: "Bob", addedAt: 2),
        GroupMemberRecord(
          groupId: group, groupDid: "did:key:z\(group)Dave", displayName: "Dave", addedAt: 2,
          leftAt: 3, leftReason: "REMOVED"),
      ] {
        _ = try await storage.groupMembers.insertMember(record)
      }
    }
  }

  private var removals: GroupRemoveOutboxStore {
    GroupRemoveOutboxStore(database: storage.database)
  }

  private var catchingUp: StoreRatchetPeerDirectory {
    let history = FixedRestoredHistory(nil)
    return StoreRatchetPeerDirectory(
      conversationStore: storage.conversations, groupMemberStore: storage.groupMembers,
      groupInviteStore: GroupInviteStore(database: storage.database),
      messageStore: MessageStore(database: storage.database), contactStore: storage.contacts,
      deviceStore: storage.deviceStore, history: history, devices: storage.devices,
      groupCatchUp: GroupCatchUp(
        members: storage.groupMembers,
        rosterOutbox: GroupRosterOutboxStore(database: storage.database),
        removeOutbox: removals,
        leaveOutbox: GroupLeaveOutboxStore(database: storage.database),
        messages: MessageStore(database: storage.database),
        preferences: InMemoryAutoDownloadPreferences(), history: history,
        clock: ManualClock(wallMillis: 1_800_000_000_000), draw: { 0 }))
  }

  @Test("a frame says adm only to the member our row records as the group's admin")
  func recordsAsAdmin() async throws {
    try await givenGroups()
    _ = try await storage.groupMembers.insertMember(
      GroupMemberRecord(
        groupId: "joined", groupDid: "did:key:zJoinedOurs", displayName: "Me", isSelf: true,
        addedAt: 1, addedByDid: "did:key:zAdmin", adminDid: "did:key:zAdmin"))
    let directory = catchingUp

    #expect(
      try await directory.recordsAsAdmin(
        ourDid: "did:key:zJoinedOurs", peerDid: "did:key:zAdmin"))
    #expect(
      try await !directory.recordsAsAdmin(
        ourDid: "did:key:zJoinedOurs", peerDid: "did:key:zMember"))
    #expect(try await !directory.recordsAsAdmin(ourDid: "did:key:zOurs", peerDid: "did:key:zAdmin"))
  }

  @Test(
    "a member's first mark is kept where we are the admin, and in a group handed to us brings the earlier removals once"
  )
  func namesUsAdmin() async throws {
    try await givenGroups()
    let directory = catchingUp

    for _ in 0..<2 {
      try await directory.namesUsAdmin(
        ourDid: "did:key:zOurs", peerDid: "did:key:zhandedBob")
      try await directory.namesUsAdmin(
        ourDid: "did:key:zOursToo", peerDid: "did:key:zcreatorBob")
    }
    // A member who is gone, and a DID that is none of the group's
    try await directory.namesUsAdmin(ourDid: "did:key:zOurs", peerDid: "did:key:zhandedDave")
    try await directory.namesUsAdmin(ourDid: "did:key:zOurs", peerDid: "did:key:zcreatorBob")

    for (group, did, marked) in [
      ("handed", "did:key:zhandedBob", "did:key:zOurs"),
      ("creator", "did:key:zcreatorBob", "did:key:zOursToo"),
      ("handed", "did:key:zhandedDave", nil),
    ] as [(String, String, String?)] {
      #expect(
        try await storage.groupMembers.getMember(groupId: group, groupDid: did)?.adminDid == marked)
    }
    #expect(
      try await removals.getAllQueued().map { [$0.groupId, $0.removedDid, $0.recipientDid] }
        == [["handed", "did:key:zhandedDave", "did:key:zhandedBob"]])
  }

  @Test("the have_until is the archive's reach, whatever the newest message is now")
  func haveUntilIsTheArchivesReach() async throws {
    // A message sent after the restore is newer than the archive: told so, a peer would never
    // resend what the lost phone missed
    try await storage.insert(
      conversationRecord(
        id: "c-1",
        participants: [
          participant("did:peer:2.Me", "Me", isCurrentUser: true),
          participant("did:peer:2.Bob", "Bob", isCurrentUser: false),
        ]))
    try await MessageStore(database: storage.database).insertNewMessage(
      MessageRecord(
        id: "after", wireId: "after", conversationId: "c-1", senderId: "did:peer:2.Me",
        content: "sent after the restore", timestamp: 9_000, status: "SENT", type: "TEXT"))

    #expect(try await directory(FixedRestoredHistory(2_000)).haveUntil() == 2_000)
  }

  @Test(
    "an archive that held no message says so with zero, and a device that never restored with nil")
  func zeroAndNil() async throws {
    #expect(try await directory(FixedRestoredHistory(0)).haveUntil() == 0)
    #expect(try await directory(FixedRestoredHistory(nil)).haveUntil() == nil)
  }

  @Test("a history that cannot be read throws, and is never nil")
  func unreadableHistoryThrows() async throws {
    let history = FixedRestoredHistory(2_000)
    history.makeUnreadable()

    await #expect(throws: (any Error).self) { try await directory(history).haveUntil() }
  }

  @Test(
    "the chat of a pair is a direct one, never one with an organisation or our own notes",
    arguments: [
      (ConversationType.direct, true), (.whistle, false), (.noteToSelf, false),
    ])
  func chatOfAPair(type: ConversationType, isFound: Bool) async throws {
    try await storage.insert(
      conversationRecord(
        id: "c-1", type: type,
        participants: [
          participant("did:peer:2.Me", "Me", isCurrentUser: true),
          participant("did:peer:2.Bob", "Bob", isCurrentUser: false),
        ]))

    let found = try await directory(FixedRestoredHistory(nil))
      .conversationOf(ourDid: "did:peer:2.Me", peerDid: "did:peer:2.Bob")

    #expect(found == (isFound ? "c-1" : nil))
  }

  @Test("our root and a device of ours are a known pair, our root and a stranger are not")
  func ownDeviceMailboxPairIsKnown() async throws {
    _ = try await storage.deviceStore.apply(
      DeviceListRecord(rootDid: "did:peer:2.Me", own: true, version: 1, tag: "t", blob: Data()),
      devices: [
        DeviceRecord(
          rootDid: "did:peer:2.Me", deviceDid: "did:peer:2.MeLaptop",
          ik: Data(repeating: 1, count: 32))
      ], now: 1)
    let directory = directory(FixedRestoredHistory(nil))

    #expect(
      try await directory.isKnownPeer(ourDid: "did:peer:2.Me", peerDid: "did:peer:2.MeLaptop"))
    #expect(
      try await directory.isKnownPeer(ourDid: "did:peer:2.MeLaptop", peerDid: "did:peer:2.Me"))
    #expect(
      try await !directory.isKnownPeer(ourDid: "did:peer:2.Me", peerDid: "did:peer:2.Stranger"))
  }

  @Test("the main device has no device row: its own root pairs with itself once it holds its list")
  func mainDeviceOwnRootPair() async throws {
    let directory = directory(FixedRestoredHistory(nil))
    #expect(try await !directory.isKnownPeer(ourDid: "did:peer:2.Me", peerDid: "did:peer:2.Me"))

    _ = try await storage.deviceStore.apply(
      DeviceListRecord(rootDid: "did:peer:2.Me", own: true, version: 1, tag: "t", blob: Data()),
      devices: [], now: 1)

    #expect(try await directory.isKnownPeer(ourDid: "did:peer:2.Me", peerDid: "did:peer:2.Me"))
    #expect(
      try await !directory.isKnownPeer(ourDid: "did:peer:2.Me", peerDid: "did:peer:2.Stranger"))
  }

  @Test("a peer that restored its device gets a line in its chat and loses the verified flag")
  func peerRestoredDevice() async throws {
    try await storage.insert(
      conversationRecord(
        id: "c-1",
        participants: [
          participant("did:peer:2.Me", "Me", isCurrentUser: true),
          participant("did:peer:2.Bob", "Bob", isCurrentUser: false),
        ]))
    _ = try await storage.conversations.markVerified(conversationId: "c-1", via: "scan", at: 1)

    try await directory(FixedRestoredHistory(nil)).peerRestoredDevice(
      ourDid: "did:peer:2.Me", peerDid: "did:peer:2.Bob", at: 5_000)

    let record = try #require(try await storage.conversations.getConversationById("c-1"))
    #expect(record.verifiedVia == nil)
    let messages = try await storage.database.read { db in try MessageRecord.fetchAll(db) }
    #expect(messages.map(\.content) == [SystemLineCodec.restoredContent(did: "did:peer:2.Bob")])
    #expect(messages.first?.type == "SYSTEM")
  }

  @Test(
    "a device DID of the peer or of ours is a known peer through its root, a retired one is not")
  func knownPeerThroughTheDevices() async throws {
    try await storage.insert(
      conversationRecord(
        id: "c-1",
        participants: [
          participant("did:peer:2.Me", "Me", isCurrentUser: true),
          participant("did:peer:2.Bob", "Bob", isCurrentUser: false),
        ]))
    let ik = Data(repeating: 9, count: 32)
    let list = DeviceListRecord(
      rootDid: "did:peer:2.Bob", own: false, version: 5, tag: "t", blob: Data())
    _ = try await storage.deviceStore.apply(
      list,
      devices: [DeviceRecord(rootDid: "did:peer:2.Bob", deviceDid: "did:peer:2.BobPhone2", ik: ik)],
      now: 1)
    let ours = DeviceListRecord(
      rootDid: "did:peer:2.Me", own: true, version: 1, tag: "u", blob: Data())
    _ = try await storage.deviceStore.apply(
      ours,
      devices: [
        DeviceRecord(
          rootDid: "did:peer:2.Me", deviceDid: "did:peer:2.MeLinked", ik: ik, thisDevice: true)
      ], now: 1)
    let peers = directory(FixedRestoredHistory(nil))

    #expect(
      try await peers.isKnownPeer(ourDid: "did:peer:2.MeLinked", peerDid: "did:peer:2.BobPhone2"))

    let removed = DeviceListRecord(
      rootDid: "did:peer:2.Bob", own: false, version: 6, tag: "t2", blob: Data())
    _ = try await storage.deviceStore.apply(removed, devices: [], now: 2)

    #expect(
      try await !peers.isKnownPeer(ourDid: "did:peer:2.MeLinked", peerDid: "did:peer:2.BobPhone2"))
  }

  @Test("a pair begins at its oldest message, and a chat with a lifetime counts as old")
  func pairAge() async throws {
    for id in ["plain", "timed"] {
      try await storage.insert(
        conversationRecord(
          id: id,
          participants: [
            participant("did:peer:2.Me\(id)", "Me", isCurrentUser: true),
            participant("did:peer:2.Bob\(id)", "Bob", isCurrentUser: false),
          ], timestamp: 9_000))
      try await MessageStore(database: storage.database).insertNewMessage(
        MessageRecord(
          id: "m-\(id)", wireId: "m-\(id)", conversationId: id, senderId: "did:peer:2.Me\(id)",
          content: "hi", timestamp: 4_000, status: "SENT", type: "TEXT"))
    }
    try await storage.execute("UPDATE conversations SET disappear_secs = 3600 WHERE id = 'timed'")

    let since = try await directory(FixedRestoredHistory(nil)).allPeers()
      .reduce(into: [String: Int64]()) { $0[$1.pair.peerDid] = $1.since }

    #expect(since == ["did:peer:2.Bobplain": 4_000, "did:peer:2.Bobtimed": 0])
  }
}
