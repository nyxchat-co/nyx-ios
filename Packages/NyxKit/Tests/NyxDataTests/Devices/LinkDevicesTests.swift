import Foundation
import GRDB
import NyxDomain
import NyxFixtures
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxData
@testable import NyxPersistence

/// Linking, unlinking and asking the main device: the main device's use cases over a fake link
/// transport and a scripted wire.
@Suite(.timeLimit(.minutes(1)))
struct LinkDevicesTests {
  private static let nonce = String(repeating: "ab", count: 16)

  private let storage: TestDatabase
  private let wire = ScriptedControlWire()
  private let transport = FakeDeviceLinkTransport()
  private let store: DeviceStore
  private let directory: DeviceDirectory
  private let outbox: SyncOutbox

  init() throws {
    storage = try TestDatabase()
    store = storage.deviceStore
    directory = DeviceDirectory(store: store)
    outbox = SyncOutbox(
      store: SyncStore(database: storage.database), devices: store,
      conversations: storage.conversations, contacts: ContactStore(database: storage.database),
      wire: wire, draw: { $0.lowerBound }, clock: ManualClock(wallMillis: 1_000))
  }

  private func code(level: PrivacyLevel = .standard) -> LinkCode {
    LinkCode(
      did: "did:peer:new", nonce: Self.nonce, level: level, platform: "ios",
      keys: InviteKeys(
        ik: Data(repeating: 1, count: 32), otk: Data(repeating: 2, count: 32), caps: 1,
        kh: Data(repeating: 3, count: 32)))
  }

  private func linker(subscribed: Bool = true) -> LinkDeviceUseCase {
    LinkDeviceUseCase(
      env: FakeLinkEnvironment(subscribed: subscribed), transport: transport, store: store,
      directory: directory,
      snapshots: SnapshotSender(
        archive: EmptyLinkArchive(), contacts: NoContactRows(), outbox: outbox),
      outbox: outbox,
      roots: OwnRoots(conversations: storage.conversations, groupMembers: storage.groupMembers),
      unlink: unlinkUseCase(storage: storage, outbox: outbox, transport: transport),
      pending: MemoryPendingLink(), isolated: LinkPairSyncRoutes())
  }

  @Test("a main device this one left is told so over their pair, once")
  func owesTheMainDeviceALeft() async throws {
    try await store.oweUnlink(
      OwnDeviceRecord(
        id: "n1", name: "phone", platform: "android", main: true, linkOurDid: "l-ours",
        linkPeerDid: "l-main"))
    let owed = OwedUnlinks(store: store, transport: transport, isolated: LinkPairSyncRoutes())

    await owed.run()
    await owed.run()

    #expect(transport.sentEnvelopes.count == 1)
    #expect(transport.sentEnvelopes.first?.contains(#""t":"left""#) == true)
    #expect(try await store.owedUnlinks().isEmpty)
    #expect(transport.retired == ["l-main"])
  }

  @Test("a link code is refused without a subscription and no pair is stored for it")
  func refusedWithoutSubscription() async throws {
    let use = linker(subscribed: false)
    let outcome = await use.link(code())
    await use.refusal?.value

    #expect(outcome == .refused(.noSubscription))
    // The one DID minted is the short-lived pair that tells the device why, retired at once
    #expect(transport.minted == 1 && transport.retired == ["did:peer:new"])
    #expect(try await store.ownDevices().isEmpty)
  }

  @Test("linking stores the pair first and sends link on it")
  func linksAPair() async throws {
    let outcome = await linker().link(code())

    #expect(outcome == .linked)
    let device = try #require(try await store.ownDevice(id: Self.nonce))
    #expect(device.linkPeerDid == "did:peer:new" && !device.main && device.name.isEmpty)
    #expect(wire.sent.isEmpty)
    #expect(transport.sentEnvelopes.count == 1)
    #expect(transport.sentEnvelopes[0].contains("/link"))
  }

  @Test("a link that cannot be sent leaves no pair behind")
  func failedLinkLeavesNothing() async throws {
    transport.sendResult = .refused

    #expect(await linker().link(code()) == .failed)
    #expect(try await store.ownDevices().isEmpty)
    #expect(transport.retired == ["did:peer:new"])
  }

  @Test("a link-accept names the pending device")
  func acceptNamesTheDevice() async throws {
    let use = linker()
    _ = await use.link(code())
    await use.accepted(
      peerDid: "did:peer:new", LinkAcceptBody(nonce: Self.nonce, name: "Tablet", platform: "ios"))

    #expect(try await store.ownDevice(id: Self.nonce)?.name == "Tablet")
  }

  @Test(
    "a new device that says it gives closings is not asked to update before they are in",
    arguments: [true, false])
  func saysItGivesClosings(gives: Bool) async throws {
    let use = linker()
    _ = await use.link(code())
    await use.accepted(
      peerDid: "did:peer:new",
      LinkAcceptBody(nonce: Self.nonce, name: "Tablet", platform: "ios", closings: gives))

    #expect(try await store.uncuttableDevices() == (gives ? [] : [Self.nonce]))
  }

  @Test("a linked device is told the account's level, queued ahead of the snapshot")
  func levelToldAtLinking() async throws {
    wire.answer(.noSession)
    // A rev taken from a linked device, below the clock, which says 1 000
    _ = try await SyncStore(database: storage.database).raiseRev("settings", to: 500, now: 0)
    let use = linker()
    _ = await use.link(code())
    await use.accepted(
      peerDid: "did:peer:new", LinkAcceptBody(nonce: Self.nonce, name: "Tablet", platform: "ios"))

    let queued = try await SyncStore(database: storage.database).pending(deviceId: Self.nonce)
    #expect(queued.map(\.kind) == ["settings", "snapshot"])
    let told = try JSONObject(parsing: try #require(queued.first?.body))
    #expect(told.optString("level") == "standard" && told.optLong("rev") == 501)
  }

  @Test("a waiting chat the snapshot carried is taken off the computer when it ends")
  func endOfACarriedChat() async throws {
    wire.answer(.noSession)
    try await storage.insert(
      conversationRecord(
        id: "c1", status: .pending,
        participants: [
          participant("did:me", "Me", isCurrentUser: true),
          participant("did:ana", "Ana", isCurrentUser: false),
        ]))
    let use = linker()
    _ = await use.link(code())
    await use.accepted(
      peerDid: "did:peer:new", LinkAcceptBody(nonce: Self.nonce, name: "Mac", platform: "desktop"))

    try await storage.conversations.deleteConversationById("c1")
    await outbox.chatEnded(conversationId: "c1", moved: false)

    let queued = try await SyncStore(database: storage.database).pending(deviceId: Self.nonce)
    #expect(queued.contains { $0.body.contains("chat-delete") })
  }

  @Test("a link-accept for a pair that no running link owns names nothing")
  func acceptOfADroppedLinkIsIgnored() async throws {
    try await store.putOwnDevice(
      OwnDeviceRecord(
        id: Self.nonce, name: "", platform: "ios", main: false, linkOurDid: "did:peer:ours",
        linkPeerDid: "did:peer:new"))

    await linker().accepted(
      peerDid: "did:peer:new", LinkAcceptBody(nonce: Self.nonce, name: "Tablet", platform: "ios"))

    #expect(try await store.ownDevice(id: Self.nonce)?.name == "")
    #expect(try await SyncStore(database: storage.database).pending(deviceId: Self.nonce).isEmpty)
  }

  @Test("removing a device queues unlink, forgets the pair and retires its DIDs")
  func unlinks() async throws {
    _ = await linker().link(code())
    let lists = OwnDeviceLists(
      store: store,
      roots: OwnRoots(conversations: storage.conversations, groupMembers: storage.groupMembers),
      signer: FakeLinkSigner(), outbox: outbox, oweList: { _, _, _, _ in },
      spares: { _, _ in nil }, usedLocally: { _ in false }, forgetDevice: { _ in },
      isMailbox: { _ in false }, isMaximum: { false },
      transaction: GRDBTransactionRunner(database: storage.database))
    let unlink = UnlinkDeviceUseCase(
      store: store, directory: directory, lists: lists, outbox: outbox, transport: transport,
      closes: owedCloses(storage), flush: {})

    let outcome = await unlink(Self.nonce)

    #expect(outcome != .refused)
    #expect(try await store.ownDevice(id: Self.nonce) == nil)
    #expect(transport.retired.contains("did:peer:new"))
  }

  @Test("a linked device that says it left is taken off the lists and the device list")
  func leftDeviceIsRemoved() async throws {
    _ = await linker().link(code())
    try await store.putThisDevice(
      DeviceRecord(
        rootDid: "did:peer:2.EzRoot", deviceDid: "did:mb:tablet", ik: Data(repeating: 4, count: 32),
        ownerDeviceId: Self.nonce))

    await unlinkUseCase(storage: storage, outbox: outbox, transport: transport)
      .left(ownDeviceId: Self.nonce)

    #expect(try await store.ownDevice(id: Self.nonce) == nil)
    #expect(try await store.devices(ownedBy: Self.nonce).isEmpty)
    #expect(transport.retired.contains("did:peer:new"))
    #expect(transport.sentEnvelopes.count == 1)
  }

  @Test(
    "a device that is removed or leaves has its closings presented, the account DID last",
    arguments: [false, true])
  func removalCloses(left: Bool) async throws {
    _ = await linker().link(code())
    let closings = ClosingStore(database: storage.database)
    for (did, account) in [("a-account", true), ("b-chat", false)] {
      try await closings.put(
        DeviceClosingRecord(
          did: did, ownDeviceId: Self.nonce, via: "did:root", sig: FakeCloser.closing(did),
          account: account, link: false))
    }
    let wire = FakeDidCloser()
    let unlink = unlinkUseCase(
      storage: storage, outbox: outbox, transport: transport, closings: wire)

    if left {
      await unlink.left(ownDeviceId: Self.nonce)
    } else {
      _ = await unlink(Self.nonce)
    }

    #expect(wire.presented == ["b-chat", "a-account"])
  }

  @Test(
    "a code refused for want of a subscription is told to the device that showed it, once, after the PIN, over a pair that is then retired"
  )
  func refusalIsTold() async throws {
    let use = linker(subscribed: false)
    let text = LinkCodec.encode(code())

    guard case .ok(let read) = await use.check(text) else {
      Issue.record("The camera read refused the code")
      return
    }
    #expect(await use.refusal == nil && transport.sentEnvelopes.isEmpty)
    #expect(await use.link(read) == .refused(.noSubscription))
    #expect(await use.link(read) == .refused(.noSubscription))
    await use.refusal?.value

    #expect(transport.sentEnvelopes.count == 1)
    let envelope = try #require(transport.sentEnvelopes.first)
    #expect(envelope.contains("link-refused") && envelope.contains("no-subscription"))
    #expect(envelope.contains(Self.nonce))
    #expect(transport.retired == ["did:peer:new"])
    #expect(try await store.ownDevices().isEmpty)
  }

  @Test("a refusal ends the joining device's code and keeps the reason; another code's is dropped")
  func joinerTakesTheRefusal() async throws {
    let rig = JoinRig(
      db: storage, outbox: outbox, transport: transport,
      env: FakeLinkEnvironment(subscribed: true), archive: EmptyLinkArchive())
    let (progress, join) = (rig.progress, rig.join)
    try await store.putOwnDevice(
      OwnDeviceRecord(
        id: Self.nonce, name: "", platform: "", main: true, linkOurDid: "did:peer:ours",
        linkPeerDid: ""))
    progress.set(.showingCode)

    await join.onRefused(ourDid: "did:peer:ours", LinkRefusedBody(nonce: "other", reason: "limit"))
    #expect(progress.step == .showingCode)

    await join.onRefused(
      ourDid: "did:peer:ours", LinkRefusedBody(nonce: Self.nonce, reason: "limit"))

    #expect(progress.step == .refused(.limit))
    #expect(try await store.ownDevices().isEmpty)
  }

  @Test("a removed device that was not reached keeps its unlink owed until the mediator takes it")
  func unreachedUnlinkIsRetried() async throws {
    _ = await linker().link(code())
    let lists = OwnDeviceLists(
      store: store,
      roots: OwnRoots(conversations: storage.conversations, groupMembers: storage.groupMembers),
      signer: FakeLinkSigner(), outbox: outbox, oweList: { _, _, _, _ in },
      spares: { _, _ in nil }, usedLocally: { _ in false }, forgetDevice: { _ in },
      isMailbox: { _ in false }, isMaximum: { false },
      transaction: GRDBTransactionRunner(database: storage.database))
    wire.answer(.unconfirmed)
    let outcome = await UnlinkDeviceUseCase(
      store: store, directory: directory, lists: lists, outbox: outbox, transport: transport,
      closes: owedCloses(storage), flush: {}
    )(Self.nonce)

    #expect(outcome == .removedUnreached)
    #expect(try await store.ownDevice(id: Self.nonce) == nil)
    #expect(try await store.owedUnlinks().map(\.id) == [Self.nonce])
    #expect(!transport.retired.contains("did:peer:new"))

    let owed = OwedUnlinks(store: store, transport: transport, isolated: NoIsolatedMailboxes())
    transport.sendResult = .unconfirmed
    await owed.run()
    #expect(try await store.owedUnlinks().count == 1)
    #expect(!transport.retired.contains("did:peer:new"))

    transport.sendResult = .acked
    await owed.run()
    #expect(try await store.owedUnlinks().isEmpty)
    #expect(transport.retired.contains("did:peer:new"))
  }

  @Test("an unlink that could not be queued is not said to have reached the device, and stays owed")
  func unqueuedUnlinkIsOwed() async throws {
    _ = await linker().link(code())
    try await storage.database.write { db in
      try db.execute(
        sql: """
          CREATE TRIGGER no_room BEFORE INSERT ON sync_outbox \
          BEGIN SELECT RAISE(ABORT, 'no room'); END
          """)
    }

    let outcome = await unlinkUseCase(storage: storage, outbox: outbox, transport: transport)(
      Self.nonce)

    #expect(outcome == .removedUnreached)
    #expect(try await store.ownDevice(id: Self.nonce) == nil)
    #expect(try await store.owedUnlinks().map(\.id) == [Self.nonce])
    #expect(!transport.retired.contains("did:peer:new"))
  }

  @Test("an owed unlink is retried when its pair's link mailbox authenticates, not another's")
  func unlinkRetriedOnItsMailbox() async throws {
    try await store.oweUnlink(
      OwnDeviceRecord(
        id: Self.nonce, name: "", platform: "ios", main: false, linkOurDid: "did:mb:link",
        linkPeerDid: "did:peer:new"))
    try await store.oweUnlink(
      OwnDeviceRecord(
        id: "second", name: "", platform: "ios", main: false, linkOurDid: "did:mb:second",
        linkPeerDid: "did:peer:second"))
    let owed = OwedUnlinks(store: store, transport: transport, isolated: EveryMailbox())

    // The pass of a main connection writes to no pair that has a mailbox of its own
    await owed.run()
    await owed.run(onLink: "did:mb:other")
    #expect(transport.sentEnvelopes.isEmpty)

    await owed.run(onLink: "did:mb:link")
    #expect(transport.sentEnvelopes.count == 1)
    #expect(try await store.owedUnlinks().map(\.id) == ["second"])
  }

  @Test("a device that was filed when the list could not be signed is named on the next report")
  func unsignedDeviceHeals() async throws {
    let root = "did:peer:2.EzRoot"
    let device = "did:peer:2.EzDevice"
    let ik = Data(repeating: 9, count: 32)
    try await storage.insert(
      conversationRecord(
        id: "c1",
        participants: [
          participant(root, "Me", isCurrentUser: true),
          participant("did:peer:2.EzAna", "Ana", isCurrentUser: false),
        ]))
    _ = await linker().link(code())
    let tablet = try #require(try await store.ownDevice(id: Self.nonce))
    // The run before stopped here: the row is filed and no list names it
    try await store.putThisDevice(
      DeviceRecord(rootDid: root, deviceDid: device, ik: ik, ownerDeviceId: tablet.id))
    let lists = OwnDeviceLists(
      store: store,
      roots: OwnRoots(conversations: storage.conversations, groupMembers: storage.groupMembers),
      signer: NamingListSigner(), outbox: outbox, oweList: { _, _, _, _ in },
      spares: { _, _ in nil }, usedLocally: { _ in false }, forgetDevice: { _ in },
      isMailbox: { _ in false }, isMaximum: { false },
      transaction: GRDBTransactionRunner(database: storage.database))
    let keys = DeviceKeys(root: root, did: device, ik: ik, mailbox: false, bundles: [])

    try await lists.takeKeys(from: tablet, keys)

    let list = try #require(try await store.list(root: root))
    #expect(DeviceListBlob.devices(of: list.blob) == [device])
    #expect(wire.sent.contains { $0.envelope.contains("lists") })

    try await lists.takeKeys(from: tablet, keys)
    let again = try await store.list(root: root)
    #expect(again?.version == list.version, "a named one is not signed again")
  }

  @Test("a removal that cannot be stored is not said to be refused, and the device stays")
  func removalNotStored() async throws {
    _ = await linker().link(code())
    try await storage.database.write { db in
      try db.execute(
        sql: "CREATE TRIGGER keep_device BEFORE DELETE ON own_devices "
          + "BEGIN SELECT RAISE(ABORT, 'no'); END")
    }

    let outcome = await unlinkUseCase(storage: storage, outbox: outbox, transport: transport)(
      Self.nonce)

    #expect(outcome == .failed)
    #expect(try await store.ownDevice(id: Self.nonce) != nil)
  }

  @Test("a removal is finished when the task that asked for it is cancelled")
  func removalOutlivesItsCaller() async throws {
    _ = await linker().link(code())
    let unlink = unlinkUseCase(storage: storage, outbox: outbox, transport: transport)
    let nonce = Self.nonce

    let asked = Task {
      withUnsafeCurrentTask { $0?.cancel() }
      return await unlink(nonce)
    }

    #expect(await asked.value != .failed)
    #expect(try await store.ownDevice(id: nonce) == nil)
  }

  @Test("only the removal of a lost device sends what is owed at once", arguments: [false, true])
  func lostDeviceSendsAtOnce(lost: Bool) async throws {
    _ = await linker().link(code())
    let flushed = OSAllocatedUnfairLock(initialState: 0)
    let unlink = unlinkUseCase(
      storage: storage, outbox: outbox, transport: transport,
      flush: { flushed.withLock { $0 += 1 } })

    _ = await unlink(Self.nonce, atOnce: lost)

    #expect(flushed.withLock { $0 } == (lost ? 1 : 0))
  }

  @Test("removing a device forgets its sessions and no one else's")
  func unlinkForgetsItsSessions() async throws {
    _ = await linker().link(code())
    let ratchet = RatchetStore(database: storage.database)
    let ours = "did:peer:2.EzRoot"
    let gone = "did:peer:2.EzGone"
    let others = ["did:peer:2.EzAna", "did:peer:2.EzOtherDevice"]
    for peer in [gone] + others {
      try await ratchet.putPeer(
        RatchetPeerRecord(
          ourDid: ours, peerDid: peer, peerIk: Data(repeating: 1, count: 32), lastInitTime: 1,
          initSentAt: 0, resendOwed: false, resendHaveUntil: nil, helloOwed: true))
    }
    try await store.putThisDevice(
      DeviceRecord(
        rootDid: ours, deviceDid: gone, ik: Data(repeating: 9, count: 32),
        ownerDeviceId: Self.nonce))

    await unlinkUseCase(storage: storage, outbox: outbox, transport: transport)(Self.nonce)

    #expect(try await ratchet.getPeer(ourDid: ours, peerDid: gone) == nil)
    for peer in others {
      #expect(try await ratchet.getPeer(ourDid: ours, peerDid: peer) != nil)
    }
  }

  @Test(
    "a new device's list and a removed one's are owed, marked at once only for a lost device",
    arguments: [false, true])
  func linkingListIsQuiet(hasSpare: Bool) async throws {
    let root = "did:peer:2.EzRoot"
    let peer = "did:peer:2.EzAna"
    try await storage.insert(
      conversationRecord(
        id: "c1",
        participants: [
          participant(root, "Me", isCurrentUser: true),
          participant(peer, "Ana", isCurrentUser: false),
        ]))
    _ = await linker().link(code())
    let device = try #require(try await store.ownDevice(id: Self.nonce))
    let owed = OSAllocatedUnfairLock(initialState: [Int]())
    let lists = OwnDeviceLists(
      store: store,
      roots: OwnRoots(conversations: storage.conversations, groupMembers: storage.groupMembers),
      signer: FakeLinkSigner(), outbox: outbox,
      oweList: { _, recipient, _, removal in
        if recipient == peer { owed.withLock { $0.append(removal) } }
      },
      spares: { root, peer in
        hasSpare
          ? SpareHandOver(
            root: root, peer: peer, ik: Data(repeating: 3, count: 32),
            spare: SpareBundle(
              otk: Data(repeating: 4, count: 32), kem: Data(repeating: 5, count: 1184), caps: 0))
          : nil
      }, usedLocally: { _ in false }, forgetDevice: { _ in }, isMailbox: { _ in false },
      isMaximum: { false },
      transaction: GRDBTransactionRunner(database: storage.database))
    let spare = SpareBundle(
      otk: Data(repeating: 4, count: 32), kem: Data(repeating: 5, count: 1184), caps: 0)
    let keys = DeviceKeys(
      root: root, did: "did:peer:2.EzDevice", ik: Data(repeating: 9, count: 32), mailbox: false,
      bundles: [DeviceKeyBundle(owner: "did:peer:2.EzDevice", peer: peer, spare: spare)])

    try await lists.takeKeys(from: device, keys)
    try await lists.withdraw(ownDeviceId: device.id)
    try await lists.withdraw(ownDeviceId: device.id, atOnce: true)

    #expect(
      owed.withLock { $0 } == [RemovalTelling.none, RemovalTelling.quiet, RemovalTelling.atOnce])
  }

  @Test("a removed device's DID is forgotten again once its row is retired")
  func forgottenAgainOnceRetired() async throws {
    let did = "did:peer:2.EzDevice"
    _ = await linker().link(code())
    let device = try #require(try await store.ownDevice(id: Self.nonce))
    try await store.putThisDevice(
      DeviceRecord(
        rootDid: "did:peer:2.EzRoot", deviceDid: did, ik: Data(repeating: 9, count: 32),
        ownerDeviceId: device.id))
    let store = store
    let forgot = OSAllocatedUnfairLock(initialState: [Bool]())
    let lists = OwnDeviceLists(
      store: store,
      roots: OwnRoots(conversations: storage.conversations, groupMembers: storage.groupMembers),
      signer: FakeLinkSigner(), outbox: outbox, oweList: { _, _, _, _ in },
      spares: { _, _ in nil }, usedLocally: { _ in false },
      forgetDevice: { gone in
        let retired = try await store.device(gone)?.retiredAt != nil
        forgot.withLock { $0.append(retired) }
      }, isMailbox: { _ in false }, isMaximum: { false },
      transaction: GRDBTransactionRunner(database: storage.database))

    try await lists.withdraw(ownDeviceId: device.id)

    // Before the row is retired, for a run that stops in between, and after it, for a frame of the
    // device taken meanwhile, which would have pinned it anew
    #expect(forgot.withLock { $0 } == [false, true])
  }

  private final class FiledContacts: ContactRowSource {
    private let words = OSAllocatedUnfairLock(initialState: [Bool]())

    /// Whether each item filed came from the main device.
    var fromMain: [Bool] { words.withLock { $0 } }

    func contactRow(of conversationId: String) async -> ContactRow? { nil }
    func file(_ rows: [ContactRow], fromMain: Bool) async -> [String] {
      words.withLock { $0.append(fromMain) }
      return []
    }
  }

  @Test(
    "a contact ahead of the snapshot is left out, and one behind it is filed on its sender's word",
    arguments: [
      (JoinStage.paired, false, [Bool]()), (JoinStage.filed, false, [false]),
      (JoinStage.filed, true, [true]),
    ])
  func contactAndSnapshot(stage: JoinStage, main: Bool, filed: [Bool]) async throws {
    let rig = JoinRig(
      db: storage, outbox: outbox, transport: transport,
      env: LevelEnvironment(chosen: .standard), archive: EmptyLinkArchive(),
      marker: MemoryJoinMarker(stage))
    let contacts = FiledContacts()
    let items = LinkSyncItems(
      join: { rig.join }, lists: { preconditionFailure("a contact asks for no list") },
      requests: requests(), leaver: rig.leaver,
      closings: { preconditionFailure("a contact asks for no closing") },
      held: { preconditionFailure("a contact gives no closing") },
      contacts: contacts)
    let device = OwnDeviceRecord(
      id: "d1", name: "Other", platform: "ios", main: main, linkOurDid: "o", linkPeerDid: "p")

    try await items.take(
      LinkItems.contact([ContactRow(conv: "c1", kind: ContactRow.direct, name: "Ana", data: [])]),
      from: device)

    #expect(contacts.fromMain == filed)
  }

  @Test("an ask with no main device to ask is answered at once")
  func askWithoutMain() async throws {
    let requests = requests()

    #expect(await requests.ask(Ask.showCode) == .noMainDevice)
  }

  @Test("an answer nobody asked for ages out instead of piling up")
  func earlyAnswersAgeOut() async throws {
    let clock = OSAllocatedUnfairLock(initialState: ContinuousClock.now)
    let requests = RootRequests(
      store: store, directory: directory, outbox: outbox, ops: FakeRootOps(),
      anonymity: FixedAnonymity(isOn: false), arrival: MemoryHistoryArrival(),
      announced: { _, _ in }, now: { clock.withLock { $0 } })

    await requests.onAnswer(Answer(id: "a1", ok: true, result: JSONObject()))
    clock.withLock { $0 += .seconds(61) }
    await requests.onAnswer(Answer(id: "a2", ok: true, result: JSONObject()))

    #expect(await requests.earlyCount == 1)
  }

  @Test("an ask the main device does not answer in time times out")
  func askTimesOut() async throws {
    try await store.putOwnDevice(
      OwnDeviceRecord(
        id: "main", name: "phone", platform: "android", main: true, linkOurDid: "o",
        linkPeerDid: "p"))
    let requests = requests()

    #expect(await requests.ask(Ask.showCode, timeout: .milliseconds(50)) == .timedOut)
  }

  @Test("the same thing asked again waits for the first ask, and a late answer ends it")
  func askOnceSendsOneAsk() async throws {
    try await store.putOwnDevice(
      OwnDeviceRecord(
        id: "main", name: "phone", platform: "android", main: true, linkOurDid: "o",
        linkPeerDid: "p"))
    let requests = requests()
    let args = JSONObject(["name": .string("Friends")])
    func ask() async -> RootRequests.Reply {
      await requests.askOnce(Ask.createGroup, args: args, timeout: .milliseconds(50))
    }

    #expect(await ask() == .timedOut)
    #expect(await ask() == .timedOut)
    #expect(wire.sent.count == 1)
    #expect(wire.sent[0].envelope.contains("\"at\""))

    let sent = try #require(await requests.unansweredIds.first)
    await requests.onAnswer(Answer(id: sent, ok: true, result: JSONObject()))
    #expect(await ask() == .done(JSONObject()))
    #expect(await ask() == .timedOut)
    #expect(wire.sent.count == 2, "an answered ask is over, so this is a new one")
  }

  private static let mainOnlyOps = [
    Ask.showCode, Ask.takeCode, Ask.createGroup, Ask.acceptGroup, Ask.inviteGroup,
  ]

  @Test(
    "at Maximum the main device runs nothing for a linked one and answers main-only",
    arguments: mainOnlyOps)
  func mainKeepsItsAsksAtMaximum(op: String) async throws {
    let device = try await linkedDevice()
    let ops = FakeRootOps()
    let args = JSONObject([
      "code": .string("good words"), "name": .string("Friends"), "group_id": .string("g1"),
      "members": .array(JSONArray([.string("did:peer:ana")])),
      "at": .integer(SystemClock().currentTimeMillis),
    ])

    await requests(anonymity: true, ops: ops).take(from: device, Ask(id: "a8", op: op, args: args))

    #expect(ops.ran.isEmpty)
    #expect(wire.sent.count == 1 && wire.sent[0].envelope.contains("main-only"))
  }

  @Test(
    "a linked device asks by the level its main device last said, whatever its own is",
    arguments: [false, true])
  func linkedAsksByTheMainLevel(ownAtMaximum: Bool) async throws {
    try await store.putOwnDevice(
      OwnDeviceRecord(
        id: "main", name: "phone", platform: "android", main: true, linkOurDid: "o",
        linkPeerDid: "p"))
    let requests = requests(anonymity: ownAtMaximum)
    let maximum = try #require(PrivacyLevel.allCases.firstIndex(of: .maximum))

    // Not said yet: asked, and the main device decides
    #expect(await requests.ask(Ask.showCode, timeout: .milliseconds(50)) == .timedOut)
    #expect(wire.sent.count == 1)

    try await store.noteMainLevel(maximum, rev: 1, now: 0)
    for op in Self.mainOnlyOps {
      #expect(await requests.ask(op, timeout: .milliseconds(50)) == .failed("main-only"))
      #expect(
        await requests.askOnce(op, args: JSONObject(), timeout: .milliseconds(50))
          == .failed("main-only"))
    }
    #expect(wire.sent.count == 1)
    #expect(try await SyncStore(database: storage.database).pending(deviceId: "main").isEmpty)

    // What makes no DID at the main device still goes
    _ = await requests.ask(Ask.history, timeout: .milliseconds(50))
    #expect(wire.sent.count == 2)

    // The main device has left Maximum
    try await store.noteMainLevel(0, rev: 2, now: 0)
    #expect(await requests.ask(Ask.takeCode, timeout: .milliseconds(50)) == .timedOut)
    #expect(wire.sent.count == 3)

    // Raised here, which the main device takes over
    try await store.noteRaisedLevel(maximum, rev: 3)
    #expect(await requests.ask(Ask.takeCode, timeout: .milliseconds(50)) == .failed("main-only"))
    #expect(wire.sent.count == 3)
  }

  /// `announce_v1.json`: the ask and the answers as both apps write them.
  private static func announceFixture() throws -> JSONObject {
    try JSONObject(
      parsing: String(decoding: try Fixtures.data("announce_v1.json"), as: UTF8.self))
  }

  /// The one sync item of the frame that left.
  private func sentItem() throws -> JSONObject {
    let envelope = try JSONObject(parsing: try #require(wire.sent.last).envelope)
    let body =
      try envelope.optJSONObject("body") ?? JSONObject(parsing: envelope.optString("body"))
    return try #require(body.optJSONArray("items")?.optJSONObject(0))
  }

  @Test("a linked device writes the announce ask of the fixture")
  func announceAskOfTheFixture() async throws {
    let fixture = try #require(try Self.announceFixture().optJSONObject("ask"))
    let args = try #require(fixture.optJSONObject("args"))
    try await store.putOwnDevice(
      OwnDeviceRecord(
        id: "main", name: "phone", platform: "android", main: true, linkOurDid: "o",
        linkPeerDid: "p"))
    let requests = RootRequests(
      store: store, directory: directory, outbox: outbox, ops: FakeRootOps(),
      anonymity: FixedAnonymity(isOn: false), arrival: MemoryHistoryArrival(),
      announced: { _, _ in }, clock: ManualClock(wallMillis: args.optLong("at")))

    _ = await requests.askOnce(
      Ask.announce, args: JSONObject(["conv": .string(args.optString("conv"))]),
      timeout: .milliseconds(50))

    var written = try sentItem()
    written.put("id", fixture.optString("id"))
    #expect(written == fixture)
  }

  struct Announced: Sendable, CustomTestStringConvertible {
    /// The answer of the fixture.
    let testDescription: String
    var maximum = false
    var owes = false
    /// How long after the ask was made the main device takes it.
    var after: Int64 = 0
    var sends = true
    var op = Ask.announce
  }

  @Test(
    "the main device answers announce as the fixture does, and sends nothing it refuses",
    arguments: [
      Announced(testDescription: "done"),
      Announced(testDescription: "owed", owes: true, after: 10 * 60_000),
      Announced(testDescription: "stale", after: 10 * 60_000 + 1, sends: false),
      Announced(testDescription: "main_only", maximum: true, sends: false),
      Announced(testDescription: "unsupported", sends: false, op: "not-an-ask"),
    ])
  func announceAnswers(row: Announced) async throws {
    let fixture = try Self.announceFixture()
    let ask = try #require(fixture.optJSONObject("ask"))
    let args = try #require(ask.optJSONObject("args"))
    let device = try await linkedDevice()
    let ops = FakeRootOps()
    if row.owes {
      let owed = try #require(
        fixture.optJSONObject("owed")?.optJSONObject("result")?.optJSONArray("owed"))
      ops.owes((0..<owed.count).compactMap { owed.optNonEmptyString($0) })
    }
    let requests = requests(
      anonymity: row.maximum, ops: ops,
      clock: ManualClock(wallMillis: args.optLong("at") + row.after))

    await requests.take(from: device, Ask(id: ask.optString("id"), op: row.op, args: args))
    await requests.announcementsEnd()

    #expect(ops.ran == (row.sends ? ["announce \(args.optString("conv"))"] : []))
    #expect(try sentItem() == fixture.optJSONObject(row.testDescription))
  }

  @Test("a chat that still speaks from its mailbox sends no list on an ask")
  func announceOfAMailboxChat() async throws {
    let fixture = try Self.announceFixture()
    let ask = try #require(fixture.optJSONObject("ask"))
    let args = try #require(ask.optJSONObject("args"))
    let device = try await linkedDevice()
    let ops = FakeRootOps()
    ops.moveToMailbox()
    let requests = requests(ops: ops, clock: ManualClock(wallMillis: args.optLong("at")))

    await requests.take(
      from: device, Ask(id: ask.optString("id"), op: Ask.announce, args: args))
    await requests.announcementsEnd()

    #expect(ops.ran.isEmpty)
    #expect(try sentItem() == fixture.optJSONObject("main_only"))
  }

  private static func announce(_ id: String, _ conv: String = "c1") -> Ask {
    Ask(
      id: id, op: Ask.announce,
      args: JSONObject([
        "conv": .string(conv), "at": .integer(SystemClock().currentTimeMillis),
      ]))
  }

  @Test("an announce does not hold up the caller, runs one at a time for a chat and ends at a lock")
  func announceBesideTheRest() async throws {
    let device = try await linkedDevice()
    let ops = FakeRootOps()
    let requests = requests(ops: ops)
    ops.hold()

    await requests.take(from: device, Self.announce("a1"))
    await requests.take(from: device, Self.announce("a2"))
    #expect(await waitUntil { ops.ran == ["announce c1"] })
    #expect(wire.sent.isEmpty)
    ops.release()
    await requests.announcementsEnd()
    #expect(ops.ran.count == 2, "the second ran after the first")
    #expect(wire.sent.count == 2)

    ops.hold()
    await requests.take(from: device, Self.announce("a3"))
    #expect(await waitUntil { ops.ran.count == 3 })
    await requests.onLocked()
    ops.release()
    await requests.take(from: device, Self.announce("a4", "c2"))
    await requests.announcementsEnd()
    #expect(wire.sent.count == 3, "the run the lock ended answers nothing")
    #expect(try sentItem().optString("id") == "a4")
  }

  private func putMainDevice() async throws {
    try await store.putOwnDevice(
      OwnDeviceRecord(
        id: "main", name: "phone", platform: "android", main: true, linkOurDid: "o",
        linkPeerDid: "p"))
  }

  /// The ids of the asks that left, in order.
  private func askIds() throws -> [String] {
    try wire.sent.map { frame in
      let envelope = try JSONObject(parsing: frame.envelope)
      let body =
        try envelope.optJSONObject("body") ?? JSONObject(parsing: envelope.optString("body"))
      return try #require(body.optJSONArray("items")?.optJSONObject(0)).optString("id")
    }
  }

  @Test("an announce of one chat is not forgotten for an ask of another, and a lock forgets it")
  func announceKeptAcrossChats() async throws {
    try await putMainDevice()
    let clock = ManualClock(wallMillis: 1_800_000_000_000)
    let requests = requests(clock: clock)
    let late = OSAllocatedUnfairLock(initialState: [String]())
    func announce(_ chat: String) async {
      _ = await requests.askOnce(
        Ask.announce, args: JSONObject(["conv": .string(chat)]), timeout: .milliseconds(20),
        later: { _ in late.withLock { $0.append(chat) } })
    }

    await announce("c1")
    clock.advance(by: .seconds(11 * 60))
    await announce("c2")
    await requests.onAnswer(Answer(id: try askIds()[0], ok: true, result: JSONObject()))
    #expect(await waitUntil { late.withLock { $0 } == ["c1"] })

    // Answered, so the next of it is a new ask; and one of before a lock is nobody's
    await announce("c1")
    #expect(wire.sent.count == 3)
    await requests.onLocked()
    // The chats the asks name leave memory with no next use
    let deadline = ContinuousClock.now + .seconds(10)
    while await !requests.unansweredIds.isEmpty, ContinuousClock.now < deadline {
      try await Task.sleep(for: .milliseconds(5))
    }
    #expect(await requests.unansweredIds.isEmpty)
    await announce("c2")
    await requests.onAnswer(Answer(id: try askIds()[1], ok: true, result: JSONObject()))
    #expect(wire.sent.count == 4)
    #expect(late.withLock { $0 } == ["c1"])
  }

  @Test("a stale answer says whether the ask had lain long, and the next is written by its time")
  func staleAnswerTellsTheTime() async throws {
    try await putMainDevice()
    let wall = ManualClock(wallMillis: 1_800_000_000_000)
    let monotonic = OSAllocatedUnfairLock(initialState: ContinuousClock.now)
    let requests = requests(now: { monotonic.withLock { $0 } }, clock: wall)
    let told = OSAllocatedUnfairLock(initialState: [RootRequests.Reply]())
    func announce(_ chat: String) async {
      _ = await requests.askOnce(
        Ask.announce, args: JSONObject(["conv": .string(chat)]), timeout: .milliseconds(20),
        later: { reply in told.withLock { $0.append(reply) } })
    }
    let ahead: Int64 = 3 * 60 * 60_000

    func staleAfter(_ chat: String, _ lay: Duration) async throws {
      await announce(chat)
      monotonic.withLock { $0 += lay }
      await requests.onAnswer(
        Answer(
          id: try #require(try askIds().last), ok: false,
          result: JSONObject([
            "error": .string("stale"), "now": .integer(wall.currentTimeMillis + ahead),
          ])))
    }
    func lastAt() throws -> Int64 {
      try #require(try sentItem().optJSONObject("args")).optLong("at")
    }

    // One that lay long says nothing of the clocks now, and neither does one nobody waits for
    try await staleAfter("c1", .seconds(601))
    #expect(await waitUntil { told.withLock { $0.count } == 1 })
    await requests.onAnswer(
      Answer(
        id: "nobody", ok: false,
        result: JSONObject([
          "error": .string("stale"), "now": .integer(wall.currentTimeMillis + ahead),
        ])))
    await announce("c2")
    #expect(try lastAt() == wall.currentTimeMillis)

    try await staleAfter("c3", .seconds(600))
    #expect(await waitUntil { told.withLock { $0.count } == 2 })
    await announce("c4")

    #expect(told.withLock { $0 } == [.lapsed, .failed("stale")])
    #expect(try lastAt() == wall.currentTimeMillis + ahead)
  }

  @Test("a done that names its chat counts with no ask waiting for it, as after a lock")
  func answerAfterTheAsk() async throws {
    try await putMainDevice()
    let announced = OSAllocatedUnfairLock(initialState: [String]())
    let requests = requests(announced: { chat, _ in announced.withLock { $0.append(chat) } })
    let done = try #require(try Self.announceFixture().optJSONObject("done"))
    let conv = try #require(done.optJSONObject("result")).optString("announced")
    let named = JSONObject(["announced": .string(conv)])

    // Waited for: it goes to the one who asked
    let asked = Task {
      await requests.askOnce(
        Ask.announce, args: JSONObject(["conv": .string(conv)]), timeout: .seconds(10))
    }
    #expect(await waitUntil { wire.sent.count == 1 })
    await requests.onAnswer(Answer(id: try askIds()[0], ok: true, result: named))
    #expect(await asked.value == .done(named))
    #expect(announced.withLock { $0 }.isEmpty)

    // Nobody's: counted only when it is done and names the chat it announced, which the answer of a
    // `take-code` does not
    await requests.onAnswer(Answer(id: "old-1", ok: true, result: JSONObject()))
    await requests.onAnswer(Answer(id: "old-2", ok: false, result: named))
    await requests.onAnswer(
      Answer(id: "old-3", ok: true, result: JSONObject(["conv": .string(conv)])))
    #expect(announced.withLock { $0 }.isEmpty)
    await requests.onAnswer(Answer(id: "old-4", ok: true, result: named))
    #expect(announced.withLock { $0 } == [conv])
  }

  @Test("an announce queued before its device was removed sends nothing")
  func removedBeforeServed() async throws {
    let device = try await linkedDevice()
    let ops = FakeRootOps()
    let requests = requests(ops: ops)
    ops.hold()
    await requests.take(from: device, Self.announce("a1"))
    await requests.take(from: device, Self.announce("a2"))
    #expect(await waitUntil { ops.ran == ["announce c1"] })

    try await store.deleteOwnDevice(id: device.id)
    ops.release()
    await requests.announcementsEnd()

    #expect(ops.ran == ["announce c1"])
  }

  @Test("the main device reads what an accept-group ask names, and a 1.0 ask with a row alone")
  func mainReadsTheNamedInvite() async throws {
    let device = try await linkedDevice()
    let ops = FakeRootOps()
    let requests = requests(ops: ops)

    await requests.take(
      from: device,
      Ask(
        id: "a1", op: Ask.acceptGroup,
        args: JSONObject([
          "group_id": .string("row"), "group": .string("g1"), "inviter": .string("did:inviter"),
        ])))
    await requests.take(
      from: device,
      Ask(id: "a2", op: Ask.acceptGroup, args: JSONObject(["group_id": .string("row")])))

    #expect(ops.ran == ["acceptGroup row g1 did:inviter", "acceptGroup row - -"])
  }

  @Test("the main device answers an ask from a linked device with its own use case")
  func mainAnswersAsk() async throws {
    let device = OwnDeviceRecord(
      id: "d2", name: "tablet", platform: "ios", main: false, linkOurDid: "o2", linkPeerDid: "p2")
    try await store.putOwnDevice(device)
    let requests = requests()

    await requests.take(from: device, Ask(id: "a1", op: Ask.showCode, args: JSONObject()))

    #expect(wire.sent.count == 1 && wire.sent[0].to == "p2")
  }

  @Test("the main device takes the code a linked device typed and answers with the chat it made")
  func mainTakesTheCode() async throws {
    let device = try await linkedDevice()
    let args = JSONObject(["code": .string("good words")])

    await requests().take(from: device, Ask(id: "a2", op: Ask.takeCode, args: args))
    await requests().take(
      from: device,
      Ask(id: "a3", op: Ask.takeCode, args: JSONObject(["code": .string("bad words")])))

    #expect(wire.sent.count == 2)
    #expect(wire.sent[0].envelope.contains("conv-1"))
    #expect(!wire.sent[1].envelope.contains("conv-1"))
    #expect(wire.sent[1].envelope.contains("failed"))
  }

  @Test(
    "a code the main device does not take is answered with why: known, invalid or failed",
    arguments: [("known code", "known"), ("no code", "invalid"), ("other", "failed")])
  func mainAnswersWhyACodeWasNotTaken(code: String, error: String) async throws {
    let device = try await linkedDevice()

    await requests().take(
      from: device,
      Ask(id: "a5", op: Ask.takeCode, args: JSONObject(["code": .string(code)])))

    #expect(wire.sent.count == 1)
    #expect(wire.sent[0].envelope.contains(error))
  }

  @Test("the main device invites for a linked device, but not for an ask too far from its clock")
  func mainInvitesIntoAGroup() async throws {
    let device = try await linkedDevice()
    let now = SystemClock().currentTimeMillis
    func answer(at: Int64?) async throws -> String? {
      var args = JSONObject([
        "group_id": .string("g1"), "members": .array(JSONArray([.string("did:peer:ana")])),
      ])
      if let at { args.put("at", at) }
      await requests().take(
        from: device, Ask(id: "a6", op: Ask.inviteGroup, args: args))
      let envelope = try #require(wire.sent.last).envelope
      return ["failed", "stale", "main-only"].first(where: envelope.contains)
    }

    #expect(try await answer(at: now) == nil)
    #expect(try await answer(at: now + 9 * 60 * 1_000) == nil)
    for at in [now - 11 * 60 * 1_000, now + 11 * 60 * 1_000, nil] {
      #expect(try await answer(at: at) == "stale")
    }
  }

  @Test("the main device invites with a new group, and makes none for an old ask")
  func mainCreatesAGroup() async throws {
    let device = try await linkedDevice()
    let now = SystemClock().currentTimeMillis
    func answer(at: Int64?) async throws -> String? {
      var args = JSONObject([
        "name": .string("Friends"), "members": .array(JSONArray([.string("did:peer:ana")])),
      ])
      if let at { args.put("at", at) }
      await requests().take(
        from: device, Ask(id: "a7", op: Ask.createGroup, args: args))
      let envelope = try #require(wire.sent.last).envelope
      return ["stale", "group-of-1", "group-of-0"].first(where: envelope.contains)
    }

    #expect(try await answer(at: now) == "group-of-1")
    #expect(try await answer(at: nil) == "group-of-1", "1.0 names no time")
    #expect(try await answer(at: now - 11 * 60 * 1_000) == "stale")
  }

  @Test("a removed device whose queue cannot be read is not taken as told")
  func unreadableQueueKeepsTheUnlinkOwed() async throws {
    _ = await linker().link(code())
    // The row is queued and sent, is not confirmed, and cannot be read back from then on
    wire.answer(.unconfirmed)
    wire.onSend { [database = storage.database] in
      try? await database.write {
        try $0.execute(
          sql: """
            ALTER TABLE sync_outbox ADD COLUMN unreadable INTEGER \
            GENERATED ALWAYS AS (abs(-9223372036854775808 + id * 0)) VIRTUAL
            """)
      }
    }

    let outcome = await unlinkUseCase(storage: storage, outbox: outbox, transport: transport)(
      Self.nonce)

    #expect(outcome == .removedUnreached)
    #expect(try await store.owedUnlinks().map(\.id) == [Self.nonce])
    #expect(!transport.retired.contains("did:peer:new"))
  }

  @Test("the erase drops the code of the erased account's main device")
  func eraseDropsHistoryAnswers() async throws {
    try await mainDevice()
    let requests = requests()
    await requests.onAnswer(
      Answer(id: "old", ok: true, result: JSONObject(["qr": .string("lan-qr")])))

    await requests.forgetAll()

    #expect(await requests.historyAnswer(timeout: .milliseconds(50)) == nil)
  }

  @Test("the main device answers a history ask with the QR text of the LAN transfer")
  func mainAnswersHistory() async throws {
    let device = try await linkedDevice()

    await requests().take(from: device, Ask(id: "a4", op: Ask.history, args: JSONObject()))

    #expect(wire.sent.count == 1 && wire.sent[0].envelope.contains("lan-qr"))
  }

  private func mainDevice() async throws {
    try await store.putOwnDevice(
      OwnDeviceRecord(
        id: "main", name: "Phone", platform: "android", main: true, linkOurDid: "o",
        linkPeerDid: "p"))
  }

  @Test("an ask for the history is kept, and only a person's one goes at once at Maximum")
  func historyAskWaitsForAPerson() async throws {
    let arrival = MemoryHistoryArrival()
    let requests = requests(anonymity: true, arrival: arrival)
    #expect(try await !requests.askForHistory(byPerson: true, nowMs: 5))
    try await mainDevice()

    #expect(try await requests.askForHistory(byPerson: false, nowMs: 5))
    #expect(try arrival.ask()?.at == 5)
    #expect(wire.sent.isEmpty)

    await requests.hurryHistory()
    #expect(wire.sent.count == 1)
  }

  @Test(
    "a code to dial counts from any ask of this device, a refusal only from the one that is out")
  func historyAnswers() async throws {
    try await mainDevice()
    let arrival = MemoryHistoryArrival()
    let requests = requests(arrival: arrival)
    let code = JSONObject(["qr": .string("lan-qr")])
    let refusal = JSONObject(["error": .string("failed")])
    #expect(try await requests.askForHistory(byPerson: true, nowMs: 1))
    let first = try #require(try arrival.ask()?.id)

    await requests.onAnswer(Answer(id: "old", ok: false, result: refusal))
    #expect(await requests.historyAnswer(timeout: .milliseconds(50)) == nil)
    await requests.onAnswer(Answer(id: "old", ok: true, result: code))
    #expect(await requests.historyAnswer(timeout: .milliseconds(50))?.reply == .done(code))
    await requests.onAnswer(Answer(id: first, ok: false, result: refusal))
    #expect(await requests.historyAnswer(timeout: .milliseconds(50))?.reply == .failed("failed"))

    // One that came when nobody waited is dialled before another is asked for
    await requests.onAnswer(Answer(id: first, ok: true, result: code))
    #expect(try await requests.askForHistory(byPerson: true, nowMs: 2))
    #expect(wire.sent.count == 1)
    #expect(await requests.historyAnswer(timeout: .milliseconds(50))?.reply == .done(code))
  }

  @Test("a code that waited out its life is not handed over, and the next try asks anew")
  func aKeptCodeLapses() async throws {
    try await mainDevice()
    let arrival = MemoryHistoryArrival()
    let started = ContinuousClock.now
    let passed = OSAllocatedUnfairLock(initialState: Duration.zero)
    let requests = requests(arrival: arrival, now: { started + passed.withLock { $0 } })
    let code = JSONObject(["qr": .string("lan-qr")])
    #expect(try await requests.askForHistory(byPerson: true, nowMs: 1))
    let first = try #require(try arrival.ask()?.id)

    await requests.onAnswer(Answer(id: first, ok: true, result: code))
    #expect(try arrival.ask() == nil, "answered: nothing stands")
    passed.withLock { $0 = .seconds(TransferTiming.qrTtlSeconds) }

    #expect(try await requests.askForHistory(byPerson: true, nowMs: 2))
    #expect(wire.sent.count == 2)
    #expect(await requests.historyAnswer(timeout: .milliseconds(50)) == nil)
  }

  private static func group(_ id: String) -> Ask {
    Ask(id: id, op: Ask.createGroup, args: JSONObject(["name": .string("Friends")]))
  }

  @Test("an ask that comes again is told its outcome and run once, for the device that made it")
  func askRunsOnce() async throws {
    let device = try await linkedDevice()
    let other = OwnDeviceRecord(
      id: "d3", name: "desk", platform: "mac", main: false, linkOurDid: "o3", linkPeerDid: "p3")
    try await store.putOwnDevice(other)
    let ops = FakeRootOps()
    let requests = requests(ops: ops)

    await requests.take(from: device, Self.group("a1"))
    await requests.take(from: device, Self.group("a1"))

    #expect(ops.ran == ["createGroup"])
    #expect(wire.sent.count == 2)
    // What was made is not kept, so only the first answer names it
    #expect(answersSent(naming: "group-of-0") == 1)
    // The id is the asker's own: another device's ask under it is another ask
    await requests.take(from: other, Self.group("a1"))
    #expect(ops.ran == ["createGroup", "createGroup"])
  }

  @Test("an ask that comes again while it is being worked on is not run beside it")
  func askUnderWayRunsOnce() async throws {
    let device = try await linkedDevice()
    let ops = FakeRootOps()
    ops.hold()
    let requests = requests(ops: ops)

    let first = Task { await requests.take(from: device, Self.group("a1")) }
    try await waitUntil { !ops.ran.isEmpty }
    let second = Task { await requests.take(from: device, Self.group("a1")) }
    #expect(await seesARepeat(requests))
    ops.release()
    await first.value
    await second.value

    #expect(ops.ran == ["createGroup"])
  }

  @Test("the answers kept are the last ones only")
  func askAnswersBounded() async throws {
    let device = try await linkedDevice()
    let ops = FakeRootOps()
    let requests = requests(ops: ops)

    for index in 0...RootRequests.maxTaken {
      await requests.take(from: device, Self.group("a\(index)"))
    }
    await requests.take(from: device, Self.group("a\(RootRequests.maxTaken)"))
    await requests.take(from: device, Self.group("a0"))

    #expect(ops.ran.count == RootRequests.maxTaken + 2)
  }

  /// Whether an ask that came again has reached `requests`: what a second delivery waits on.
  private func seesARepeat(_ requests: RootRequests) async -> Bool {
    let clock = ContinuousClock()
    let deadline = clock.now.advanced(by: .seconds(60))
    while await requests.repeats == 0 {
      if clock.now >= deadline { return false }
      try? await Task.sleep(for: .milliseconds(1))
    }
    return true
  }

  private func answersSent(naming text: String) -> Int {
    wire.sent.reduce(0) { $0 + $1.envelope.components(separatedBy: text).count - 1 }
  }

  @Test("an ask that hands out a code or a secret is run again, and its answer is not kept")
  func secretAnswersNotKept() async throws {
    let device = try await linkedDevice()
    let ops = FakeRootOps()
    let requests = requests(ops: ops)

    for op in [Ask.showCode, Ask.history, Ask.showCode, Ask.history] {
      await requests.take(from: device, Ask(id: op, op: op, args: JSONObject()))
    }

    #expect(ops.ran == ["showCode", "history", "showCode", "history"])
    #expect(await requests.keptCount == 0)
  }

  @Test("a code asked for again while it is being made is not made beside itself, and after is")
  func secretUnderWay() async throws {
    let device = try await linkedDevice()
    let ops = FakeRootOps()
    ops.hold()
    let requests = requests(ops: ops)
    let ask = Ask(id: "a1", op: Ask.showCode, args: JSONObject())

    let first = Task { await requests.take(from: device, ask) }
    try await waitUntil { !ops.ran.isEmpty }
    let second = Task { await requests.take(from: device, ask) }
    #expect(await seesARepeat(requests))
    #expect(ops.ran == ["showCode"])
    ops.release()
    await first.value
    await second.value
    await requests.take(from: device, ask)

    #expect(ops.ran == ["showCode", "showCode"])
  }

  @Test("the erase forgets every ask")
  func eraseForgets() async throws {
    let device = try await linkedDevice()
    let requests = requests()
    await requests.take(from: device, Self.group("a1"))

    await requests.forgetAll()

    #expect(await requests.keptCount == 0)
  }

  private func linkedDevice() async throws -> OwnDeviceRecord {
    let device = OwnDeviceRecord(
      id: "d2", name: "tablet", platform: "ios", main: false, linkOurDid: "o2", linkPeerDid: "p2")
    try await store.putOwnDevice(device)
    return device
  }

  private func requests(
    anonymity: Bool = false, ops: FakeRootOps = FakeRootOps(),
    arrival: MemoryHistoryArrival = MemoryHistoryArrival(),
    now: @escaping @Sendable () -> ContinuousClock.Instant = { .now },
    clock: any NyxClock = SystemClock(),
    announced: @escaping @Sendable (String, JSONObject) async -> Void = { _, _ in }
  ) -> RootRequests {
    RootRequests(
      store: store, directory: directory, outbox: outbox, ops: ops,
      anonymity: FixedAnonymity(isOn: anonymity), arrival: arrival, announced: announced,
      now: now, clock: clock)
  }
}

struct FakeLinkEnvironment: LinkEnvironment {
  let subscribed: Bool
  func level() async -> PrivacyLevel { .standard }
  func subscribed() async -> Bool { subscribed }
  func deviceName() -> String { "Main" }
  func platform() -> String { "ios" }
}

struct NoContactRows: ContactRowSource {
  func contactRow(of conversationId: String) async -> ContactRow? { nil }
  func file(_ rows: [ContactRow], fromMain: Bool) async -> [String] { [] }
}

struct EmptyLinkArchive: LinkArchive {
  func createLink(key: [UInt8]) async -> BackupResult<Data> { .success(Data(count: 10)) }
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

/// Signs a list that names its devices, readable as a real one is.
struct NamingListSigner: ListSigner {
  func sign(root: String, version: UInt32, devices: [(did: String, ik: Data)]) async throws
    -> SignedList
  {
    SignedList(
      blob: FakeDeviceVerifier.blob(root: root, version: version, devices: devices.map(\.did)),
      tag: "t\(version)")
  }
  func tag(of blob: Data) async throws -> String { "t" }
}

struct FakeLinkSigner: ListSigner {
  func sign(root: String, version: UInt32, devices: [(did: String, ik: Data)]) async throws
    -> SignedList
  { SignedList(blob: Data(), tag: "t") }
  func tag(of blob: Data) async throws -> String { "t" }
}

private final class FakeRootOps: RootOps {
  private let calls = OSAllocatedUnfairLock(initialState: [String]())

  /// What the main device was made to do.
  var ran: [String] { calls.withLock { $0 } }

  private let held = OSAllocatedUnfairLock(initialState: false)

  private let onMailbox = OSAllocatedUnfairLock(initialState: false)

  /// Puts every chat on a mailbox.
  func moveToMailbox() { onMailbox.withLock { $0 = true } }

  func staysOffMain(conversationId: String) async -> Bool { onMailbox.withLock { $0 } }

  /// Keeps `createGroup` from ending until `release`.
  func hold() { held.withLock { $0 = true } }

  func release() { held.withLock { $0 = false } }

  private func record(_ call: String) { calls.withLock { $0.append(call) } }

  func showCode() async -> String? {
    record("showCode")
    while held.withLock({ $0 }) { try? await Task.sleep(for: .milliseconds(5)) }
    return "code"
  }
  func takeCode(_ code: String) async -> TakeCodeOutcome {
    record("takeCode")
    return switch code {
    case "good words": .sent("conv-1")
    case "known code": .known
    case "no code": .invalid
    default: .failed
    }
  }
  func createGroup(name: String, members: [String]) async -> String? {
    record("createGroup")
    while held.withLock({ $0 }) { try? await Task.sleep(for: .milliseconds(5)) }
    return "group-of-\(members.count)"
  }
  func acceptGroup(inviteId: String, groupId: String?, inviterGroupDid: String?) async -> Bool {
    record("acceptGroup \(inviteId) \(groupId ?? "-") \(inviterGroupDid ?? "-")")
    return true
  }
  private let owed = OSAllocatedUnfairLock(initialState: [String]())

  /// Whose list `announce` cannot send.
  func owes(_ recipients: [String]) { owed.withLock { $0 = recipients } }

  func announce(conversationId: String) async throws -> [String] {
    record("announce \(conversationId)")
    while held.withLock({ $0 }) { try? await Task.sleep(for: .milliseconds(5)) }
    return owed.withLock { $0 }
  }
  func inviteToGroup(_ groupId: String, members: [String]) async -> Bool {
    record("inviteToGroup")
    return groupId == "g1" && members == ["did:peer:ana"]
  }
  func history() async -> String? {
    record("history")
    return "lan-qr"
  }
}

struct NoRootMover: LinkedRootMover {
  func move(old: String, new: String) async throws {}
}

/// Every DID is a mailbox of its own.
private struct EveryMailbox: IsolatedMailboxes {
  func isIsolated(_ ourDid: String) async -> Bool { true }
  func isolatedDid(ofConversation conversationId: String) async throws -> String? { nil }
}

final class FakeDeviceLinkTransport: DeviceLinkTransport {
  private struct State {
    var minted = 0
    var sent: [String] = []
    var retired: [String] = []
    var sendResult: WireResult = .acked
    var linkBundle: PeerBundle?
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  var minted: Int { state.withLock { $0.minted } }
  var sentEnvelopes: [String] { state.withLock { $0.sent } }
  var retired: [String] { state.withLock { $0.retired } }
  var sendResult: WireResult {
    get { state.withLock { $0.sendResult } }
    set { state.withLock { $0.sendResult = newValue } }
  }

  func mintLinkDid() async -> String? {
    state.withLock { $0.minted += 1 }
    return "did:peer:ours"
  }
  func advertiseLink(_ did: String) async -> Bool { true }
  var linkBundle: PeerBundle? {
    get { state.withLock { $0.linkBundle } }
    set { state.withLock { $0.linkBundle = newValue } }
  }

  func mintLinkBundle(ourDid: String) async -> PeerBundle? { linkBundle }
  func mintDeviceDid(conversation: String) async -> String? { nil }
  func deviceDidsKept(_ dids: [String]) {}
  func discardDeviceDid(_ did: String) async {}
  func mintBundle(ourDid: String) async -> PeerBundle? { nil }
  func startSession(ourDid: String, peerDid: String, keys: InviteKeys) async -> Bool { true }
  func send(envelope: String, ourDid: String, peerDid: String) async -> WireResult {
    state.withLock {
      $0.sent.append(envelope)
      return $0.sendResult
    }
  }
  func retire(ourDid: String, peerDid: String) async {
    state.withLock { $0.retired.append(peerDid) }
  }
}

/// The removal of a device, over the fakes of the link tests.
func unlinkUseCase(
  storage: TestDatabase, outbox: SyncOutbox, transport: FakeDeviceLinkTransport,
  closings: any DidCloser = FakeDidCloser(), flush: @escaping @Sendable () async -> Void = {}
) -> UnlinkDeviceUseCase {
  let lists = OwnDeviceLists(
    store: storage.deviceStore,
    roots: OwnRoots(conversations: storage.conversations, groupMembers: storage.groupMembers),
    signer: FakeLinkSigner(), outbox: outbox, oweList: { _, _, _, _ in }, spares: { _, _ in nil },
    usedLocally: { _ in false },
    forgetDevice: { did in
      try await RatchetStore(database: storage.database).deletePairsWith(peerDid: did)
    }, isMailbox: { _ in false }, isMaximum: { false },
    transaction: GRDBTransactionRunner(database: storage.database))
  return UnlinkDeviceUseCase(
    store: storage.deviceStore, directory: DeviceDirectory(store: storage.deviceStore),
    lists: lists, outbox: outbox, transport: transport,
    closes: owedCloses(storage, wire: closings), flush: flush)
}

/// `PendingLinkStore` in memory.
final class MemoryPendingLink: PendingLinkStore {
  private let link = OSAllocatedUnfairLock<PendingLink?>(initialState: nil)

  func get() throws -> PendingLink? { link.withLock { $0 } }

  func put(_ new: PendingLink) throws { link.withLock { $0 = new } }

  func clear() throws { link.withLock { $0 = nil } }
}
