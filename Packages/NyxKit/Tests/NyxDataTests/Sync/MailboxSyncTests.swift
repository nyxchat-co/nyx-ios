import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxData

/// `sync` at Maximum: a chat's items travel between that chat's own mailboxes of the two devices,
/// one chat to a frame, and the link pair carries nothing of any chat.
@Suite(.timeLimit(.minutes(1)))
struct MailboxSyncTests {
  private static let ourLink = "did:peer:link-ours"
  private static let peerLink = "did:peer:link-theirs"
  private static let inner =
    #"{"id":"m1","type":"https://didcomm.org/basicmessage/2.0/message","body":{"content":"hi"},"created_time":5}"#

  /// The mailbox pair of each chat that has one, and our root of a chat when a frame names it.
  private struct Routes: SyncRoutes {
    var pairs: [String: (our: String, peer: String)] = [:]
    var roots: [String: String] = [:]
    var peers: [String: String] = [:]
    var unreadable: (any Error)?
    /// Whether the chat is still there: a pair is found only while it is.
    var standing: @Sendable (String) async -> Bool = { _ in true }

    func perConversation() async -> Bool { true }

    func isIsolated(_ ourDid: String) async -> Bool { ourDid.hasPrefix("did:mb:") }

    func isolatedDid(ofConversation conversationId: String) async throws -> String? {
      pairs[conversationId]?.our
    }

    func pair(of device: OwnDeviceRecord, conversationId: String) async throws -> (
      our: String, peer: String
    )? { await standing(conversationId) ? pairs[conversationId] : nil }

    func conversation(from: String, to: String) async throws -> String? {
      if let unreadable { throw unreadable }
      return from == to ? roots[from] : nil
    }

    func conversation(ofPeer peerDid: String) async -> String? { peers[peerDid] }
  }

  private let db: TestDatabase
  private let wire = ScriptedControlWire()
  private let store: SyncStore
  private let clock = ManualClock(wallMillis: 10_000)

  init() throws {
    db = try TestDatabase()
    store = SyncStore(database: db.database)
  }

  private func outbox(_ routes: any SyncRoutes) -> SyncOutbox {
    SyncOutbox(
      store: store, devices: db.deviceStore, conversations: db.conversations,
      contacts: db.contacts, wire: wire, routes: routes, clock: clock)
  }

  private func pairWith(main: Bool) async throws {
    try await db.deviceStore.putOwnDevice(
      OwnDeviceRecord(
        id: "d1", name: "Laptop", platform: "ios", main: main, linkOurDid: Self.ourLink,
        linkPeerDid: Self.peerLink))
  }

  private func chat(_ id: String, ours: String = "did:peer:2.EzMe") async throws {
    try await db.insert(
      conversationRecord(
        id: id,
        participants: [
          participant(ours, "Me", isCurrentUser: true),
          participant("did:peer:2.Ez\(id)", "Ana", isCurrentUser: false),
        ]))
  }

  /// Waits for the send a recording kicks off in the background.
  private func settled(_ done: () -> Bool) async {
    for _ in 0..<200 where !done() { try? await Task.sleep(for: .milliseconds(10)) }
  }

  private func listsOf(_ roots: [String]) -> SyncItem {
    LinkItems.lists(
      OwnLists(lists: roots.map { OwnList(root: $0, blob: Data([1, 2, 3])) }, spares: []))
  }

  @Test("a chat's items leave on that chat's own mailboxes, one chat to a frame")
  func oneChatToAFrame() async throws {
    try await pairWith(main: false)
    try await chat("c1")
    try await chat("c2")
    let outbox = outbox(
      Routes(pairs: [
        "c1": ("did:mb:ours1", "did:mb:theirs1"), "c2": ("did:mb:ours2", "did:mb:theirs2"),
      ]))

    await outbox.sent(conversationId: "c1", inner: Self.inner)
    await settled { wire.sent.count == 1 }
    await outbox.read(conversationId: "c2", until: 5)
    await outbox.flush(mailbox: "did:mb:ours2", authenticatedAt: 10_000)
    await settled { wire.sent.count == 2 }

    let frames = wire.sent
    #expect(frames.map(\.from) == ["did:mb:ours1", "did:mb:ours2"])
    #expect(frames.map(\.to) == ["did:mb:theirs1", "did:mb:theirs2"])
    #expect(try await store.pending(deviceId: "d1").isEmpty)
  }

  @Test("a frame to a peer releases the items of its chat only, and a link-up its own")
  func aFrameReleasesItsOwnChat() async throws {
    try await pairWith(main: false)
    try await chat("c1")
    try await chat("c2")
    let outbox = outbox(
      Routes(
        pairs: [
          "c1": ("did:mb:ours1", "did:mb:theirs1"), "c2": ("did:mb:ours2", "did:mb:theirs2"),
        ], peers: ["did:peer:2.Ezc1": "c1", "did:peer:2.Ezc2": "c2"]))
    await outbox.read(conversationId: "c1", until: 5)
    await outbox.read(conversationId: "c2", until: 6)
    await outbox.localDelete(conversationId: "c2", wireIds: ["m1"])
    try await Task.sleep(for: .milliseconds(100))
    #expect(wire.sent.isEmpty, "nothing leaves without a frame of the person")

    outbox.frameWent(to: "did:peer:2.Ezc1")
    await settled { wire.sent.count == 1 }
    try await Task.sleep(for: .milliseconds(100))

    #expect(wire.sent.map(\.from) == ["did:mb:ours1"])
    #expect(try await store.pending(deviceId: "d1").map(\.conversationId) == ["c2", "c2"])

    await outbox.flush()
    #expect(wire.sent.count == 1, "the pass at connect writes to no chat mailbox")
    await outbox.flush(mailbox: "did:mb:ours2", authenticatedAt: 10_000)
    #expect(wire.sent.map(\.from) == ["did:mb:ours1", "did:mb:ours2"])
    #expect(try await store.pending(deviceId: "d1").isEmpty)
  }

  @Test("a frame to a DID no chat has releases nothing at Maximum")
  func aStrangerFrameReleasesNothing() async throws {
    try await pairWith(main: false)
    try await chat("c1")
    let outbox = outbox(Routes(pairs: ["c1": ("did:mb:ours1", "did:mb:theirs1")]))
    await outbox.read(conversationId: "c1", until: 5)

    outbox.frameWent(to: "did:peer:2.Ezstranger")
    try await Task.sleep(for: .milliseconds(200))

    #expect(wire.sent.isEmpty)
  }

  @Test("an item of a chat with no mailbox pair yet waits, a relayed message too")
  func waitsForTheMailboxes() async throws {
    try await pairWith(main: true)
    try await chat("c1")
    let outbox = outbox(Routes())

    await outbox.sent(conversationId: "c1", inner: Self.inner)
    let device = try #require(try await db.deviceStore.ownDevices().first)
    try await outbox.relay(
      conversationId: "c1", from: "did:peer:2.Ezc1", receivedAt: 2,
      inner: try JSONObject(parsing: Self.inner), to: [device])
    try await Task.sleep(for: .milliseconds(300))
    await outbox.flush()

    #expect(wire.sent.isEmpty)
    #expect(try await store.pending(deviceId: "d1").map(\.kind) == ["sent", "recv"])
  }

  @Test("the lists of two roots go as one frame each on the link pair")
  func listsSplitPerRoot() async throws {
    try await pairWith(main: false)
    let outbox = outbox(Routes())

    await outbox.queueLinking(listsOf(["did:peer:r1", "did:peer:r2"]))

    #expect(wire.sent.count == 2)
    #expect(wire.sent.allSatisfy { $0.from == Self.ourLink && $0.to == Self.peerLink })
    #expect(
      wire.sent[0].envelope.contains("did:peer:r1")
        && !wire.sent[0].envelope.contains("did:peer:r2"))
    #expect(
      wire.sent[1].envelope.contains("did:peer:r2")
        && !wire.sent[1].envelope.contains("did:peer:r1"))
  }

  @Test(
    "a leave goes to our other devices before the group's mailbox closes, and one that did not go stays queued"
  )
  func leaveGoesFirst() async throws {
    try await pairWith(main: false)
    let outbox = outbox(Routes(pairs: ["c1": ("did:mb:ours1", "did:mb:theirs1")]))

    await outbox.leaving(groupId: "c1", erase: true, heard: nil)
    #expect(wire.sent.map(\.from) == ["did:mb:ours1"])
    try await outbox.groupLeft(groupId: "c1", erase: true, heard: nil)
    #expect(try await store.pending(deviceId: "d1").isEmpty)

    wire.answer(.held)
    await outbox.leaving(groupId: "c1", erase: false, heard: nil)
    #expect(try await store.pending(deviceId: "d1").count == 1)
    try await outbox.groupLeft(groupId: "c1", erase: false, heard: nil)
    #expect(try await store.pending(deviceId: "d1").count == 1)
  }

  @Test("a chat deleted for everyone is told on the mailboxes read while it stood")
  func chatDeleteReachesTheOtherDevice() async throws {
    try await pairWith(main: false)
    try await chat("c1")
    var routes = Routes(pairs: ["c1": ("did:mb:ours", "did:mb:theirs")])
    routes.standing = { [db] id in
      (try? await db.conversations.getConversationById(id)) != nil
    }
    let outbox = outbox(routes)

    await outbox.chatDeleting(conversationId: "c1")
    try await db.conversations.deleteConversationById("c1")
    await outbox.chatDeleted(conversationId: "c1")

    await settled { wire.sent.count == 1 }
    #expect(wire.sent.map(\.from) == ["did:mb:ours"])
  }

  @Test("a chat deletion that did not go is still sent after a restart, without the kept mailboxes")
  func chatDeleteOutlivesARestart() async throws {
    try await pairWith(main: false)
    try await chat("c1")
    var routes = Routes(pairs: ["c1": ("did:mb:ours", "did:mb:theirs")])
    routes.standing = { [db] id in
      (try? await db.conversations.getConversationById(id)) != nil
    }
    let outbox = outbox(routes)
    wire.answer(.held)
    await outbox.chatDeleting(conversationId: "c1")
    try await db.conversations.deleteConversationById("c1")
    await outbox.chatDeleted(conversationId: "c1")
    await settled { wire.sent.count == 1 }
    #expect(try await store.pending(deviceId: "d1").count == 1)

    wire.answer(.acked)
    await self.outbox(routes).flush(mailbox: "did:mb:ours", authenticatedAt: 10_000)

    #expect(wire.sent.map(\.from) == ["did:mb:ours", "did:mb:ours"])
    #expect(wire.sent.allSatisfy { !$0.envelope.contains("kept_") })
    #expect(try await store.pending(deviceId: "d1").isEmpty)
  }

  @Test("work caused on a mailbox sends an item of linking on that link pair only, and dials none")
  func linkingUnderAReach() async throws {
    try await db.deviceStore.putOwnDevice(
      OwnDeviceRecord(
        id: "d1", name: "Laptop", platform: "ios", main: false, linkOurDid: "did:mb:link",
        linkPeerDid: Self.peerLink))
    let outbox = outbox(Routes())
    let dials = OSAllocatedUnfairLock(initialState: [Bool]())
    wire.onSend { dials.withLock { $0.append(!NoMailboxDial.active) } }

    await MailboxReach.$current.withValue(MailboxReach(mailbox: "did:mb:other")) {
      _ = await outbox.queueFor(deviceId: "d1", items: [listsOf(["did:peer:r1"])])
    }
    try await Task.sleep(for: .milliseconds(100))
    #expect(wire.sent.isEmpty)

    await MailboxReach.$current.withValue(MailboxReach(mailbox: "did:mb:link")) {
      await outbox.flush(.linking)
    }

    #expect(wire.sent.count == 1)
    #expect(dials.withLock { $0 } == [false])
  }

  @Test("a link-up of a link pair that is a mailbox sends what is of no chat, in the control pass")
  func linkPairLinkUp() async throws {
    try await db.deviceStore.putOwnDevice(
      OwnDeviceRecord(
        id: "d1", name: "Laptop", platform: "ios", main: false, linkOurDid: "did:mb:link",
        linkPeerDid: Self.peerLink))
    let outbox = outbox(Routes())
    let repository = ControlOutboxRepositoryImpl(
      conversationStore: db.conversations, messageStore: db.messages,
      outboxStore: MessageControlOutboxStore(database: db.database),
      groupMemberStore: db.groupMembers, accountStore: db.account,
      chatDeletes: db.chatDeleteOutbox,
      transaction: GRDBTransactionRunner(database: db.database), wire: wire,
      removePacked: { _ in }, clock: clock, log: RecordingLogSink().log(.chat))
    repository.setSyncRecorder(outbox)
    _ = await outbox.queueFor(deviceId: "d1", items: [listsOf(["did:peer:r1"])], send: .later)
    #expect(wire.sent.isEmpty)

    _ = try await FlushControlOutboxUseCase(repository: repository)
      .fromMailbox("did:mb:link", authenticatedAt: 10_000)

    #expect(wire.sent.map(\.from) == ["did:mb:link"])
  }

  @Test("a frame that arrived on a link pair's mailbox takes what the pair owes, and dials none")
  func linkPairHeard() async throws {
    try await db.deviceStore.putOwnDevice(
      OwnDeviceRecord(
        id: "d1", name: "Laptop", platform: "ios", main: false, linkOurDid: "did:mb:link",
        linkPeerDid: Self.peerLink))
    let outbox = outbox(Routes())
    let dials = OSAllocatedUnfairLock(initialState: [Bool]())
    wire.onSend { dials.withLock { $0.append(!NoMailboxDial.active) } }
    _ = await outbox.queueFor(deviceId: "d1", items: [listsOf(["did:peer:r1"])], send: .later)

    await outbox.linkPairHeard()
    await MailboxReach.$current.withValue(MailboxReach(mailbox: "did:mb:other")) {
      await outbox.linkPairHeard()
    }
    #expect(wire.sent.isEmpty)

    await MailboxReach.$current.withValue(MailboxReach(mailbox: "did:mb:link")) {
      await outbox.linkPairHeard()
    }

    #expect(wire.sent.map(\.from) == ["did:mb:link"])
    #expect(dials.withLock { $0 } == [false])
  }

  @Test("the DIDs a linked device made wait for a link-up of the link pair, hours later")
  func deviceKeysWaitForTheLinkUp() async throws {
    try await db.deviceStore.putOwnDevice(
      OwnDeviceRecord(
        id: "d1", name: "Phone", platform: "ios", main: true, linkOurDid: "did:mb:link",
        linkPeerDid: Self.peerLink))
    let outbox = outbox(Routes())
    let keys = LinkItems.deviceKeys(
      DeviceKeys(root: "did:peer:r1", did: "did:peer:d1", ik: Data([4]), bundles: []))

    await outbox.queueLinking(keys, send: .atLinkUp)
    #expect(try await store.pending(deviceId: "d1").map(\.kind) == ["device-keys"])
    await MailboxReach.$current.withValue(MailboxReach(mailbox: "did:mb:link")) {
      await outbox.linkPairHeard()
      await outbox.flush(.linking)
    }
    await outbox.flush(.conversation(Conversation.noteToSelfSyncId))
    #expect(wire.sent.isEmpty)

    // A link-up right after the DID was made would tie the report to the new mailbox
    clock.advance(by: SyncOutbox.reportDelay - .milliseconds(1))
    await outbox.flush(mailbox: "did:mb:link", authenticatedAt: clock.currentTimeMillis)
    #expect(wire.sent.isEmpty)

    clock.advance(by: .milliseconds(1))
    await outbox.flush(mailbox: "did:mb:link", authenticatedAt: clock.currentTimeMillis)

    #expect(wire.sent.map(\.from) == ["did:mb:link"])
  }

  /// A linked device whose link pair is a mailbox, with a report of one DID queued for each of
  /// `roots` long enough ago.
  private func owedReports(_ roots: [String], link: String = "did:mb:link") async throws
    -> SyncOutbox
  {
    try await db.deviceStore.putOwnDevice(
      OwnDeviceRecord(
        id: "d1", name: "Phone", platform: "ios", main: true, linkOurDid: link,
        linkPeerDid: Self.peerLink))
    let outbox = outbox(Routes())
    for root in roots {
      await outbox.queueLinking(keysOf(root), send: .later)
    }
    clock.advance(by: SyncOutbox.reportDelay)
    return outbox
  }

  private func keysOf(_ root: String) -> SyncItem {
    LinkItems.deviceKeys(
      DeviceKeys(root: root, did: "\(root):device", ik: Data([4]), bundles: []))
  }

  private func linkUp(_ outbox: SyncOutbox) async {
    await outbox.flush(mailbox: "did:mb:link", authenticatedAt: clock.currentTimeMillis)
  }

  @Test("a link-up takes the report of one root, and the next one the next")
  func oneReportALinkUp() async throws {
    let outbox = try await owedReports(["did:peer:r1", "did:peer:r2"])

    await linkUp(outbox)

    #expect(wire.sent.count == 1)
    #expect(wire.sent[0].envelope.contains("did:peer:r1"))
    #expect(!wire.sent[0].envelope.contains("did:peer:r2"))

    await linkUp(outbox)

    #expect(wire.sent.count == 2)
    #expect(wire.sent[1].envelope.contains("did:peer:r2"))
  }

  @Test(
    "a link pair dialled for the person, a note to self included, carries no report on a link-up soon after",
    arguments: [true, false])
  func noReportAfterAPersonsDial(note: Bool) async throws {
    let outbox = try await owedReports(["did:peer:r1"])
    if note {
      _ = await outbox.queueFor(
        deviceId: "d1", items: [.read(conv: Conversation.noteToSelfSyncId, until: 5)], send: .later)
      await outbox.flush(.conversation(Conversation.noteToSelfSyncId))
    } else {
      await outbox.queueLinking(LinkItems.bare(.left))
    }
    #expect(wire.sent.count == 1)
    #expect(!wire.sent[0].envelope.contains("device-keys"))

    clock.advance(by: SyncOutbox.personDial)
    await linkUp(outbox)
    #expect(wire.sent.count == 1)

    clock.advance(by: .milliseconds(1))
    await linkUp(outbox)
    #expect(wire.sent.count == 2)
    #expect(wire.sent[1].envelope.contains("device-keys"))
  }

  @Test(
    "where the link pair is no mailbox the pass at connect takes the report, and no other pass does"
  )
  func reportOnAPairThatIsNoMailbox() async throws {
    let outbox = try await owedReports(["did:peer:r1"], link: Self.ourLink)

    await outbox.flush(.linking)
    await outbox.flush(.conversation(Conversation.noteToSelfSyncId))
    await outbox.linkPairHeard()
    #expect(wire.sent.isEmpty)

    await outbox.flush()

    #expect(wire.sent.count == 1)
  }

  @Test("a report still waiting does not hold a sign-out or a link")
  func aWaitingReportIsNotOwed() async throws {
    let outbox = try await owedReports(["did:peer:r1"])

    #expect(await outbox.nothingOwedTo(deviceId: "d1"))
  }

  @Test("work caused by a mailbox writes nothing to a link pair that is no mailbox")
  func causedWorkStaysOffTheMainPair() async throws {
    try await pairWith(main: false)
    let outbox = outbox(Routes())
    _ = await outbox.queueFor(deviceId: "d1", items: [listsOf(["did:peer:r1"])], send: .later)

    await MailboxReach.$current.withValue(MailboxReach(mailbox: "did:mb:chat")) {
      await outbox.flush(.linking)
    }
    #expect(wire.sent.isEmpty)

    await outbox.flush()
    #expect(wire.sent.count == 1)
  }

  /// Notes of every send whether it may dial a mailbox; the wire's hook runs once.
  private static func recordDials(
    of wire: ScriptedControlWire, into dials: OSAllocatedUnfairLock<[Bool]>
  ) {
    wire.onSend {
      dials.withLock { $0.append(!NoMailboxDial.active) }
      recordDials(of: wire, into: dials)
    }
  }

  @Test("what a link pair's mailbox owes leaves behind a note to self")
  func noteTakesTheRest() async throws {
    try await db.deviceStore.putOwnDevice(
      OwnDeviceRecord(
        id: "d1", name: "Laptop", platform: "ios", main: false, linkOurDid: "did:mb:link",
        linkPeerDid: Self.peerLink))
    let outbox = outbox(Routes())
    let dials = OSAllocatedUnfairLock(initialState: [Bool]())
    Self.recordDials(of: wire, into: dials)
    _ = await outbox.queueFor(deviceId: "d1", items: [listsOf(["did:peer:r1"])], send: .later)
    _ = await outbox.queueFor(
      deviceId: "d1", items: [.read(conv: Conversation.noteToSelfSyncId, until: 5)], send: .later)

    await outbox.flush(.conversation(Conversation.noteToSelfSyncId))

    #expect(try await store.pending(deviceId: "d1").isEmpty)
    #expect(wire.sent.map(\.from) == ["did:mb:link", "did:mb:link"])
    // The note is the person's own message and may bring the link up; the rest goes behind it
    #expect(dials.withLock { $0 } == [true, false])
  }

  @Test("a note to self tells of the link pairs it goes to, so they take it a gap apart")
  func noteSpreadsTheLinkPairs() async throws {
    for device in ["d1", "d2"] {
      try await db.deviceStore.putOwnDevice(
        OwnDeviceRecord(
          id: device, name: device, platform: "ios", main: false,
          linkOurDid: "did:mb:\(device)", linkPeerDid: "did:peer:\(device)"))
    }
    let told = OSAllocatedUnfairLock(initialState: [[String]]())
    let outbox = SyncOutbox(
      store: store, devices: db.deviceStore, conversations: db.conversations,
      contacts: db.contacts, wire: wire, routes: Routes(), clock: clock,
      spread: { [wire] pairs in
        #expect(wire.sent.isEmpty, "told before the first is written")
        told.withLock { $0.append(pairs) }
      })
    for device in ["d1", "d2"] {
      _ = await outbox.queueFor(
        deviceId: device, items: [.read(conv: Conversation.noteToSelfSyncId, until: 5)],
        send: .later)
    }

    await outbox.flush(.conversation(Conversation.noteToSelfSyncId))

    #expect(told.withLock { $0.map { Set($0) } } == [["did:mb:d1", "did:mb:d2"]])
  }

  @Test("an item of linking leaves the waiting items of the chats where they are")
  func linkingSendsNoChat() async throws {
    try await pairWith(main: false)
    let outbox = outbox(Routes(pairs: ["c1": ("did:mb:ours1", "did:mb:theirs1")]))
    await outbox.read(conversationId: "c1", until: 5)

    await outbox.queueFor(deviceId: "d1", items: [listsOf(["did:peer:r1"])])

    #expect(wire.sent.map(\.from) == [Self.ourLink])
    #expect(try await store.pending(deviceId: "d1").map(\.kind) == ["read"])
  }

  @Test("a leave that was cut off is known by its queued item, and leaving again sends one")
  func queuedLeave() async throws {
    try await pairWith(main: false)
    let outbox = outbox(Routes(pairs: ["c1": ("did:mb:ours1", "did:mb:theirs1")]))
    wire.answer(.held)
    await outbox.leaving(groupId: "c1", erase: true, heard: nil)

    #expect(
      try await outbox.queuedLeaves() == [QueuedLeave(groupId: "c1", erase: true, at: 10_000)])

    wire.answer(.acked)
    let before = wire.sent.count
    await outbox.leaving(groupId: "c1", erase: true, heard: nil)
    #expect(wire.sent.count == before + 1)
    #expect(try await outbox.queuedLeaves().isEmpty)
  }

  @Test("a leave made with the link down stays for the chat's mailbox once the group is left")
  func leaveOutlivesTheGroup() async throws {
    try await pairWith(main: false)
    let outbox = outbox(Routes(pairs: ["c1": ("did:mb:ours1", "did:mb:theirs1")]))
    wire.answer(.held)
    await outbox.leaving(groupId: "c1", erase: true, heard: nil)
    try await outbox.groupLeft(groupId: "c1", erase: true, heard: nil)

    // The group is gone, and nothing but the queued item names its mailboxes
    wire.answer(.acked)
    let later = self.outbox(Routes())
    let before = wire.sent.count
    await later.flush(mailbox: "did:mb:ours1", authenticatedAt: 10_000)

    #expect(wire.sent.dropFirst(before).map(\.from) == ["did:mb:ours1"])
    #expect(try await store.pending(deviceId: "d1").isEmpty)
  }

  @Test("a leave waits for the pass that is running, which sends it")
  func leaveBesideARunningPass() async throws {
    try await pairWith(main: false)
    let outbox = outbox(
      Routes(pairs: ["c1": ("did:mb:ours1", "did:mb:t1"), "c2": ("did:mb:ours2", "did:mb:t2")]))
    await outbox.read(conversationId: "c2", until: 5)
    let sending = TestGate()
    let release = TestGate()
    wire.onSend { [wire] in
      if wire.sent.count == 1 {
        sending.open()
        try? await release.wait()
      }
    }
    let running = Task {
      await outbox.flush(mailbox: "did:mb:ours2", authenticatedAt: 10_000)
    }
    try await sending.wait()

    let leaving = Task { await outbox.leaving(groupId: "c1", erase: true, heard: nil) }
    try await Task.sleep(for: .milliseconds(50))
    #expect(wire.sent.count == 1, "one pass at a time")
    release.open()
    await leaving.value
    await running.value

    #expect(wire.sent.map(\.from) == ["did:mb:ours2", "did:mb:ours1"])
    #expect(try await outbox.queuedLeaves().isEmpty)
  }

  @Test("below Maximum a leave waits for its transaction")
  func leaveBelowMaximum() async throws {
    try await pairWith(main: false)
    let outbox = outbox(LinkPairSyncRoutes())

    await outbox.leaving(groupId: "c1", erase: true, heard: nil)

    #expect(wire.sent.isEmpty)
    #expect(try await store.pending(deviceId: "d1").isEmpty)
  }

  // MARK: - Applying

  @Test("a member list in a chat is taken by a linked device and not by the main one")
  func rosterInAChat() async throws {
    try await db.insert(
      conversationRecord(
        id: "c1", type: .group,
        participants: [participant("did:peer:root1", "Me", isCurrentUser: true)]))
    try await db.groupMembers.insertMember(
      GroupMemberRecord(
        groupId: "c1", groupDid: "did:peer:root1", displayName: "Me", isSelf: true, addedAt: 1))
    let log = EffectLog()
    let applier = applier(Routes(roots: ["did:peer:root1": "c1"]), log: log)
    let roster = SyncItem.sent(
      conv: "c1",
      inner: SyncInner.inner(
        id: "r1", type: DIDCommType.groupMembers.rawValue, body: #"{"group_id":"c1"}"#,
        createdTime: 1))

    try await pairWith(main: false)
    try await applier.applySync(
      messageJson: frame([roster], from: "did:peer:root1", to: "did:peer:root1"))
    #expect(log.events.isEmpty)

    try await pairWith(main: true)
    try await applier.applySync(
      messageJson: frame([roster], from: "did:peer:root1", to: "did:peer:root1"))
    #expect(log.events == ["members"])
  }

  private func applier(_ routes: any SyncRoutes, log: EffectLog) -> SyncApplier {
    let transaction = GRDBTransactionRunner(database: db.database)
    let control = MessageControlRepositoryImpl(
      messageStore: db.messages, conversationStore: db.conversations,
      groupPendingFrameStore: GroupPendingFrameStore(database: db.database),
      contactStore: db.contacts, groupMemberStore: db.groupMembers, transaction: transaction,
      clock: clock)
    let deletion = MessageDeletionRepositoryImpl(
      messageStore: db.messages, attachmentStore: db.attachments,
      conversationStore: db.conversations, groupMemberStore: db.groupMembers,
      outboxStore: MessageControlOutboxStore(database: db.database),
      outgoingAttachments: FakeOutgoingAttachments(), transaction: transaction, clock: clock,
      deleteFiles: { _ in }, clearDecrypted: {}, removePacked: { _ in }, deleteBlobs: { _ in },
      log: RecordingLogSink().log(.persistence))
    let relay = StaleListRelay(
      devices: db.deviceStore, conversations: db.conversations, groupMembers: db.groupMembers,
      outbox: outbox(routes), oweList: { _, _, _ in }, release: { _, _ in }, clock: clock)
    return SyncApplier(
      store: store, devices: db.deviceStore, conversations: db.conversations,
      messages: db.messages, contacts: db.contacts, groupMembers: db.groupMembers,
      transaction: transaction, control: control, deletion: deletion,
      effects: SyncEffects(
        readvertise: { _ in }, inbound: { _ in },
        applySettings: { name, _ in log.add("settings \(name ?? "-")") }, tellLevel: {},
        members: { _ in log.add("members") }, readElsewhere: { log.add("read") },
        quietNotice: { _ in }),
      relay: relay, routes: routes, clock: clock)
  }

  private func frame(_ items: [SyncItem], from: String, to: String) -> String {
    SyncBody.frameOf(items, from: from, to: to)
  }

  @Test("a frame between our devices in a chat applies that chat's items only")
  func appliesThatChatOnly() async throws {
    try await chat("c1", ours: "did:peer:root1")
    try await chat("c2")
    let log = EffectLog()
    let applier = applier(Routes(roots: ["did:peer:root1": "c1"]), log: log)

    try await applier.applySync(
      messageJson: frame(
        [
          .read(conv: "c1", until: 9), .read(conv: "c2", until: 9),
          .settings(SyncSettingsState(rev: 1, name: "x")),
        ], from: "did:peer:root1", to: "did:peer:root1"))

    #expect(log.events == ["read"])
  }

  @Test("a frame on a chat's mailboxes from a replaced main device applies nothing")
  func replacedMainIsDroppedOnAMailbox() async throws {
    try await pairWith(main: true)
    #expect(
      try await db.deviceStore.markMainReplaced(
        ourLinkDid: Self.ourLink, mainLinkDid: Self.peerLink))
    try await chat("c1", ours: "did:peer:root1")
    let log = EffectLog()
    let applier = applier(Routes(roots: ["did:peer:root1": "c1"]), log: log)

    try await applier.applySync(
      messageJson: frame(
        [.read(conv: "c1", until: 9)], from: "did:peer:root1", to: "did:peer:root1"))

    #expect(log.events.isEmpty)
  }

  @Test("a frame whose chat cannot be looked up fails, so it is not acknowledged as a stranger's")
  func unreadableRoutesFailTheFrame() async throws {
    let applier = applier(Routes(unreadable: NyxDatabaseError.closed), log: EffectLog())

    await #expect(throws: NyxDatabaseError.closed) {
      try await applier.applySync(
        messageJson: frame(
          [.read(conv: "c1", until: 9)], from: "did:peer:root1", to: "did:peer:root1"))
    }
  }

  @Test("a message to relay that cannot be queued fails, so it is not acknowledged")
  func relayThatCannotBeQueued() async throws {
    let outbox = outbox(Routes())
    let device = OwnDeviceRecord(
      id: "d1", name: "Laptop", platform: "ios", main: false, linkOurDid: Self.ourLink,
      linkPeerDid: Self.peerLink)
    try db.database.close()

    await #expect(throws: NyxDatabaseError.closed) {
      try await outbox.relay(
        conversationId: "c1", from: "did:peer:2.EzAna", receivedAt: 1,
        inner: SyncInner.inner(id: "m1", type: "t", body: "{}", createdTime: 1),
        to: [device])
    }
  }

  @Test("a frame from a DID that is neither a link pair nor our own root in a chat applies nothing")
  func appliesNothingFromStrangers() async throws {
    try await chat("c1", ours: "did:peer:root1")
    let log = EffectLog()
    let applier = applier(Routes(roots: ["did:peer:root1": "c1"]), log: log)

    try await applier.applySync(
      messageJson: frame(
        [.read(conv: "c1", until: 9)], from: "did:peer:stranger", to: "did:peer:stranger"))
    try await applier.applySync(
      messageJson: frame(
        [.read(conv: "c1", until: 9)], from: "did:peer:root1", to: "did:peer:other"))

    #expect(log.events.isEmpty)
  }

  // MARK: - The routes of the app

  @Test("the main device speaks as the root to the device DID the other device minted for it")
  func mainDevicePair() async throws {
    try await chat("c1", ours: "did:peer:root1")
    try await pairWith(main: false)
    try await db.deviceStore.putThisDevice(
      DeviceRecord(
        rootDid: "did:peer:root1", deviceDid: "did:mb:phone1", ik: Data(count: 32),
        ownerDeviceId: "d1"))
    let routes = MailboxSyncRoutes(
      anonymity: FixedAnonymity(isOn: true), store: db.deviceStore,
      roots: OwnRoots(conversations: db.conversations, groupMembers: db.groupMembers),
      wire: FakeWhistleWire(), whistles: FakeWhistleWire())
    let device = try #require(try await db.deviceStore.ownDevice(id: "d1"))

    let pair = try await routes.pair(of: device, conversationId: "c1")

    #expect(pair?.our == "did:peer:root1" && pair?.peer == "did:mb:phone1")
    #expect(try await routes.pair(of: device, conversationId: "none") == nil)
    #expect(try await routes.conversation(from: "did:peer:root1", to: "did:peer:root1") == "c1")
  }

  @Test("a linked device speaks as its own DID of the chat to the root")
  func linkedDevicePair() async throws {
    try await chat("c1", ours: "did:peer:root1")
    try await pairWith(main: true)
    try await db.deviceStore.putThisDevice(
      DeviceRecord(
        rootDid: "did:peer:root1", deviceDid: "did:mb:phone1", ik: Data(count: 32),
        thisDevice: true))
    let routes = MailboxSyncRoutes(
      anonymity: FixedAnonymity(isOn: true), store: db.deviceStore,
      roots: OwnRoots(conversations: db.conversations, groupMembers: db.groupMembers),
      wire: FakeWhistleWire(), whistles: FakeWhistleWire())
    let device = try #require(try await db.deviceStore.ownDevice(id: "d1"))

    let pair = try await routes.pair(of: device, conversationId: "c1")

    #expect(pair?.our == "did:mb:phone1" && pair?.peer == "did:peer:root1")
  }

  @Test(
    "a whistle account is isolated at every level, any other account with its own link at Maximum",
    arguments: [true, false])
  func whistleIsolatedAtEveryLevel(maximum: Bool) async {
    let every = FakeWhistleWire()
    every.carry("did:whistle")
    every.carry("did:mailbox")
    let whistles = FakeWhistleWire()
    whistles.carry("did:whistle")
    let routes = MailboxSyncRoutes(
      anonymity: FixedAnonymity(isOn: maximum), store: db.deviceStore,
      roots: OwnRoots(conversations: db.conversations, groupMembers: db.groupMembers),
      wire: every, whistles: whistles)

    #expect(await routes.isIsolated("did:whistle"))
    #expect(await routes.isIsolated("did:mailbox") == maximum)
    #expect(await !routes.isIsolated("did:root"))
  }

  @Test("with the mode off nothing travels per chat")
  func modeOff() async throws {
    let routes = MailboxSyncRoutes(
      anonymity: FixedAnonymity(isOn: false), store: db.deviceStore,
      roots: OwnRoots(conversations: db.conversations, groupMembers: db.groupMembers),
      wire: FakeWhistleWire(), whistles: FakeWhistleWire())

    #expect(await !routes.perConversation())
    #expect(try await routes.conversation(from: "a", to: "a") == nil)
  }
}
