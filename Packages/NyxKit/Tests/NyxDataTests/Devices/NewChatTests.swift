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

/// A linked device at Maximum: which chats get a mailbox by themselves, and what it says of a chat
/// it cannot be written in yet.
@Suite(.timeLimit(.minutes(1)))
struct NewChatTests {
  private let db: TestDatabase
  private let transport = MintingTransport()
  private let outbox: SyncOutbox

  init() throws {
    db = try TestDatabase()
    outbox = SyncOutbox(
      store: SyncStore(database: db.database), devices: db.deviceStore,
      conversations: db.conversations, contacts: db.contacts, wire: ScriptedControlWire(),
      draw: { $0.lowerBound },
      clock: ManualClock(wallMillis: 10_000))
  }

  private func minter(maximum: Bool) -> DeviceMinter {
    minter(anonymity: FixedAnonymity(isOn: maximum), transport: transport)
  }

  private func minter(
    anonymity: any MaximumAnonymityRepository, transport: MintingTransport
  ) -> DeviceMinter {
    DeviceMinter(
      roots: OwnRoots(conversations: db.conversations, groupMembers: db.groupMembers),
      transport: transport, store: db.deviceStore, outbox: outbox, directory: db.devices,
      closer: FakeCloser(),
      anonymity: anonymity, levelChosen: { true }, pairIsMailbox: { _ in true })
  }

  private func linkTo(main: Bool) async throws {
    try await db.deviceStore.putOwnDevice(
      OwnDeviceRecord(
        id: "d1", name: "Other", platform: "ios", main: main, linkOurDid: "l-ours",
        linkPeerDid: "l-peer"))
  }

  private func chat(
    _ id: String, at timestamp: Int64 = 0, status: ConversationStatus = .active,
    hidden: Bool = false
  ) async throws {
    try await db.insert(
      conversationRecord(
        id: id, status: status,
        participants: [
          participant("did:peer:2.EzMe\(id)", "Me", isCurrentUser: true),
          participant("did:peer:2.EzAna\(id)", "Ana", isCurrentUser: false),
        ], timestamp: timestamp, isHidden: hidden))
  }

  private func group(_ id: String, left: Bool = false) async throws {
    try await db.insert(
      conversationRecord(
        id: id, type: .group,
        participants: [participant("did:peer:2.EzMe\(id)", "Me", isCurrentUser: true)]))
    try await db.groupMembers.insertMember(
      GroupMemberRecord(
        groupId: id, groupDid: "did:peer:2.EzMe\(id)", displayName: "Me", isSelf: true,
        addedAt: 1, leftAt: left ? 2 : nil))
  }

  private func markNew(_ id: String) async throws {
    try await db.database.write { database in
      try database.execute(
        sql: "INSERT INTO sync_revs (key, rev) VALUES (?, 1)",
        arguments: [DeviceStore.newChatPrefix + id])
    }
  }

  private func fileDevice(of id: String) async throws {
    try await db.deviceStore.putThisDevice(
      DeviceRecord(
        rootDid: "did:peer:2.EzMe\(id)", deviceDid: "did:mb:\(id)", ik: Data([1]),
        thisDevice: true))
  }

  /// The main device's list for the root of `id` names this device's DID.
  private func nameDevice(of id: String) async throws {
    let root = "did:peer:2.EzMe\(id)"
    try await db.deviceStore.putList(
      DeviceListRecord(
        rootDid: root, own: true, version: 1, tag: "tag",
        blob: FakeDeviceVerifier.blob(root: root, version: 1, devices: ["did:mb:\(id)"])))
  }

  @Test("at Maximum only the chats made after the link get a mailbox, one a pass, the latest first")
  func maximumMakesNewChatsOnly() async throws {
    try await linkTo(main: true)
    for (number, id) in ["old", "older-new", "latest-new"].enumerated() {
      try await chat(id, at: Int64(number))
    }
    try await markNew("older-new")
    try await markNew("latest-new")
    let minter = minter(maximum: true)

    #expect(try await minter.pending() == 2)
    #expect(try await minter.mintAll() == 1)
    #expect(transport.conversations == ["latest-new"])

    try await minter.mintAll()
    #expect(transport.conversations == ["latest-new", "older-new"])
    #expect(try await minter.pending() == 0)
  }

  @Test("a DID is reported with its closing, and one that cannot be signed is not kept")
  func reportedWithClosing() async throws {
    try await linkTo(main: true)
    try await chat("c1", at: 1)
    try await chat("c2", at: 2)
    // The wire takes nothing, so the report stays in the outbox, where it is read
    let wire = ScriptedControlWire()
    wire.answer(.held)
    let outbox = SyncOutbox(
      store: SyncStore(database: db.database), devices: db.deviceStore,
      conversations: db.conversations, contacts: db.contacts, wire: wire, draw: { $0.lowerBound },
      clock: ManualClock(wallMillis: 10_000))
    let minter = DeviceMinter(
      roots: OwnRoots(conversations: db.conversations, groupMembers: db.groupMembers),
      transport: transport, store: db.deviceStore, outbox: outbox, directory: db.devices,
      closer: FakeCloser(unsigned: ["did:mb:device-1"]),
      anonymity: FixedAnonymity(isOn: false), levelChosen: { true }, pairIsMailbox: { _ in true })

    #expect(try await minter.mintAll() == 1)

    let reports = try await SyncStore(database: db.database).pending(deviceId: "d1")
      .compactMap {
        SyncItem.decode(try JSONObject(parsing: $0.body)).flatMap(LinkItems.deviceKeys(of:))
      }
    #expect(reports.map(\.did) == ["did:mb:device-2"])
    #expect(reports.map(\.close) == [FakeCloser.closing("did:mb:device-2")])
    #expect(try await db.deviceStore.thisDevices().map(\.deviceDid) == ["did:mb:device-2"])
  }

  @Test("the mark of a new chat goes once its DID is stored, and with the chat")
  func marksGo() async throws {
    try await linkTo(main: true)
    for id in ["c1", "gone"] { try await markNew(id) }
    try await chat("c1")
    try await chat("c2")
    try await markNew("c2")

    try await db.deviceStore.pruneNewChats()
    #expect(try await db.deviceStore.newChats().sorted() == ["c1", "c2"])

    try await minter(maximum: true).mintAll()
    #expect(try await db.deviceStore.newChats().count == 1)
  }

  @Test("a DID whose report could not be queued is not kept, so a later pass makes the chat again")
  func didAndReportTogether() async throws {
    try await linkTo(main: true)
    try await chat("c1")
    try await db.database.write { database in
      try database.execute(
        sql: """
          CREATE TRIGGER no_report BEFORE INSERT ON sync_outbox BEGIN SELECT RAISE(ABORT, 'no'); END
          """)
    }

    await #expect(throws: (any Error).self) { try await minter(maximum: false).mintAll() }

    #expect(try await db.deviceStore.thisDevices().isEmpty)
    #expect(try await minter(maximum: false).pending() == 1)
  }

  @Test(
    "a filed chat gets its DID at once below Maximum, and at Maximum none",
    arguments: [(true, [String]()), (false, ["c1"])])
  func mintFiled(maximum: Bool, expected: [String]) async throws {
    try await linkTo(main: true)
    try await chat("c1")
    try await markNew("c1")

    try await minter(maximum: maximum).mintFiled()

    #expect(transport.conversations == expected)
  }

  @Test("a pass that the level overtakes makes no further DID")
  func levelRaisedDuringAPass() async throws {
    try await linkTo(main: true)
    try await chat("c1")
    try await chat("c2", at: 1)
    let level = FlippableAnonymity(isOn: false)
    let transport = MintingTransport { _ in level.isOn = true }
    let minter = minter(anonymity: level, transport: transport)

    try await minter.mintAll()

    #expect(transport.conversations == ["c2"])
    #expect(try await minter.pending() == 0)
  }

  struct Pass: Sendable, CustomTestStringConvertible {
    var name: String
    /// The mint, counted from 0, that is cancelled as a lock cancels it, so its DID is not kept.
    var cancelled: Int?
    var limit = DeviceMinter.maxPerPass
    /// The numbers of the DIDs of each hand-over.
    var handedOver: [[Int]]

    var testDescription: String { name }
  }

  static let passes: [Pass] = [
    Pass(name: "a whole pass", handedOver: [[1], [2, 3]]),
    Pass(name: "a pass cut short", cancelled: 2, handedOver: [[1], [2]]),
    Pass(name: "a pass that stopped at its limit", limit: 2, handedOver: [[1]]),
  ]

  @Test(
    "the first 40 DIDs of a device are handed over as each is kept, the rest after the pass",
    arguments: passes)
  func handsOver(pass: Pass) async throws {
    try await linkTo(main: true)
    for number in 1..<DeviceMinter.callableAtOnce { try await fileDevice(of: "old\(number)") }
    for (number, id) in ["c1", "c2", "c3"].enumerated() { try await chat(id, at: Int64(number)) }
    let transport = MintingTransport { mint in
      if mint == pass.cancelled { withUnsafeCurrentTask { $0?.cancel() } }
    }
    let minter = minter(anonymity: FixedAnonymity(isOn: false), transport: transport)

    _ = await Task { try await minter.mintAll(limit: pass.limit) }.result

    let expected = pass.handedOver.map { $0.map { "did:mb:device-\($0)" } }
    #expect(transport.handedOver == expected)
  }

  @Test("a chat's new DID is callable once it is kept, and a mailbox is not advertised")
  func callableAfterTheMint() async throws {
    try await linkTo(main: true)
    try await chat("c1")
    // The latest chat, so its DID is the first minted
    try await chat("c2", at: 1)
    let asked = OSAllocatedUnfairLock(initialState: 0)
    let (advertiser, mediator) = advertiser { did in
      asked.withLock { $0 += 1 }
      return did == "did:mb:device-1"
    }
    let transport = MintingTransport(advertiser: advertiser)

    try await minter(anonymity: FixedAnonymity(isOn: false), transport: transport).mintAll()
    while asked.withLock({ $0 }) < 2 || mediator.plaintexts.isEmpty {
      try await Task.sleep(for: .milliseconds(5))
    }

    #expect(mediator.plaintexts.map { $0.optString("from") } == ["did:mb:device-2"])
    let members = attributes(of: mediator.plaintexts[0], nonce: "nonce")
    #expect(members["call"] == .bool(true))
    #expect(members["call_auth"] != nil)
  }

  @Test("the link transport advertises the DIDs it is handed as callable, one after another")
  func transportAdvertisesInTurn() async throws {
    try await linkTo(main: true)
    for id in ["c1", "c2"] {
      try await chat(id)
      try await fileDevice(of: id)
    }
    let (advertiser, mediator) = advertiser()
    mediator.holdAnswers()
    let transport = NaviaLinkTransport(
      navia: FakeNaviaRepository(), origin: MediatorOriginConfig(origin: nil),
      mediatorDID: "did:peer:2.EzMediator", advertiser: advertiser,
      keyDirectory: FakeInviteKeyDirectory(), wire: ScriptedControlWire(), account: db.account,
      socket: FakeWebSocketRepository(), ratchet: { fatalError("no session is touched") },
      receiveDids: MintedMailboxes(), anonymity: FixedAnonymity(isOn: false),
      mailboxes: MailboxStore(database: db.database), closer: FakeMailboxCloser())

    transport.deviceDidsKept(["did:mb:c1", "did:mb:c2"])

    try await written(1, by: mediator)
    // Long enough for a second advertise that did not wait to be written
    try await Task.sleep(for: .milliseconds(300))
    #expect(mediator.plaintexts.count == 1)
    mediator.answerNext()
    try await written(2, by: mediator)
    mediator.answerNext()
    #expect(mediator.plaintexts.map { $0.optString("from") } == ["did:mb:c1", "did:mb:c2"])
    for frame in mediator.plaintexts {
      let members = attributes(of: frame, nonce: "nonce")
      #expect(members["call"] == .bool(true))
      #expect(members["call_auth"] != nil)
    }
  }

  /// The advertise writer on a connection with every feature, over the rows of `db`.
  private func advertiser(
    isMailbox: @escaping @Sendable (String) -> Bool = { _ in false }
  ) -> (MediatorAuthAdvertiser, FakeMediator) {
    let correlator = ControlCorrelator()
    let mediator = FakeMediator(correlator: correlator)
    correlator.onAuthenticated(
      connectionID: 1,
      session: MediatorSession(nonce: "nonce", features: Set(MediatorFeature.allCases)))
    let db = db
    let advertiser = MediatorAuthAdvertiser(
      controlClient: controlClient(
        correlator: correlator, mediator: mediator, mediatorDID: "did:peer:2.EzMediator"),
      ringAuthority: FakeCallRingAuthority(),
      attributes: {
        ReceiveDidAttributesReader(
          conversationStore: db.conversations, groupMemberStore: db.groupMembers,
          callStore: GRDBCallStore(database: db.database), deviceStore: db.deviceStore)
      },
      pushAllowed: { true }, isMailbox: { isMailbox($0) })
    return (advertiser, mediator)
  }

  /// Waits for `mediator` to have been written `count` frames, and fails after five seconds.
  private func written(_ count: Int, by mediator: FakeMediator) async throws {
    for _ in 0..<1_000 where mediator.plaintexts.count < count {
      try await Task.sleep(for: .milliseconds(5))
    }
    try #require(mediator.plaintexts.count >= count)
  }

  struct Line: Sendable, CustomTestStringConvertible {
    var name: String
    var linked = true
    var maximum = true
    var group = false
    var left = false
    var hidden = false
    var pending = false
    var marked = false
    var made = false
    var named = false
    var shows: ChatSetup?

    var testDescription: String { name }
  }

  static let lines: [Line] = [
    Line(name: "a chat the link brought", shows: .notSetUp),
    Line(name: "a chat made after it", marked: true, shows: .beingSetUp),
    Line(name: "a group we are in", group: true, shows: .notSetUp),
    Line(name: "a new group", group: true, marked: true, shows: .beingSetUp),
    Line(name: "a chat whose new DID the list does not name", made: true, shows: .beingSetUp),
    Line(name: "a chat the list names", made: true, named: true, shows: nil),
    Line(name: "below Maximum", maximum: false, shows: nil),
    Line(name: "the main device", linked: false, shows: nil),
    Line(name: "a group we left", group: true, left: true, shows: nil),
    Line(name: "a chat not accepted yet", pending: true, shows: nil),
    // A hidden chat is in no queue
    Line(name: "a hidden chat", hidden: true, marked: true, shows: .notSetUp),
  ]

  @Test("what a chat says in place of the composer", arguments: lines)
  func chatSetup(line: Line) async throws {
    try await linkTo(main: line.linked)
    if line.group {
      try await group("c1", left: line.left)
    } else {
      try await chat("c1", status: line.pending ? .pending : .active, hidden: line.hidden)
    }
    if line.marked { try await markNew("c1") }
    if line.made { try await fileDevice(of: "c1") }
    if line.named { try await nameDevice(of: "c1") }
    let setups = ChatSetups(
      store: db.deviceStore, anonymity: FixedAnonymity(isOn: line.maximum), isMailbox: { _ in true }
    )

    let first = await setups.observe("c1").first { _ in true }

    #expect(first == .some(line.shows))
  }

  @Test("the chats not set up are one list, which a chat leaves once its DID is named")
  func notReady() async throws {
    try await linkTo(main: true)
    try await chat("c1")
    try await chat("waiting", status: .pending)
    let setups = ChatSetups(
      store: db.deviceStore, anonymity: FixedAnonymity(isOn: true), isMailbox: { _ in true })
    var values = setups.observeNotReady().makeAsyncIterator()
    #expect(await values.next() == ["c1"])
    #expect(await setups.isNotReady("c1"))
    #expect(!(await setups.isNotReady("waiting")))

    try await fileDevice(of: "c1")
    #expect(await setups.isNotReady("c1"))
    try await nameDevice(of: "c1")

    #expect(await values.next() == [])
    #expect(!(await setups.isNotReady("c1")))
  }

  @Test(
    "a chat whose DID of ours takes no call has none, beside the chats not set up",
    arguments: [(true, ["new"]), (false, ["c1", "new"])] as [(Bool, Set<String>)])
  func noCall(mayCall: Bool, without: Set<String>) async throws {
    try await linkTo(main: true)
    try await chat("c1")
    try await fileDevice(of: "c1")
    try await nameDevice(of: "c1")
    try await chat("new")
    let setups = ChatSetups(
      store: db.deviceStore, anonymity: FixedAnonymity(isOn: true), isMailbox: { _ in true },
      mayCall: { _ in mayCall })

    var values = setups.observeNoCall().makeAsyncIterator()

    #expect(await values.next() == without)
  }

  @Test("a chat the list names is being set up until its mailbox may be written from")
  func heldMailbox() async throws {
    try await linkTo(main: true)
    try await chat("c1")
    try await fileDevice(of: "c1")
    let setups = ChatSetups(
      store: db.deviceStore, anonymity: FixedAnonymity(isOn: true), isMailbox: { _ in true })
    try await db.deviceStore.holdFirstWrite("did:mb:c1", until: 1)
    var values = setups.observe("c1").makeAsyncIterator()
    #expect(await values.next() == .some(.beingSetUp))

    try await nameDevice(of: "c1")
    #expect(await setups.isNotReady("c1"))
    // The hours are over, and nothing has been written yet: the line stays
    try await db.deviceStore.endFirstWriteWait("did:mb:c1")
    #expect(await setups.isNotReady("c1"))
    try await db.deviceStore.openFirstWrite("did:mb:c1")

    #expect(await values.next() == .some(nil))
    #expect(!(await setups.isNotReady("c1")))
  }

  @Test("at Maximum a device whose link pair is no mailbox makes none, and the chat stays unready")
  func pairOnTheMainConnection() async throws {
    try await linkTo(main: true)
    try await chat("new")
    try await markNew("new")
    let minter = DeviceMinter(
      roots: OwnRoots(conversations: db.conversations, groupMembers: db.groupMembers),
      transport: transport, store: db.deviceStore, outbox: outbox, directory: db.devices,
      closer: FakeCloser(),
      anonymity: FixedAnonymity(isOn: true), levelChosen: { true },
      pairIsMailbox: { $0 != "l-ours" })

    #expect(try await minter.pending() == 0)
    #expect(try await minter.mintAll() == 0)
    #expect(transport.conversations.isEmpty)
    #expect(
      await ChatSetups(
        store: db.deviceStore, anonymity: FixedAnonymity(isOn: true), isMailbox: { _ in true }
      )
      .isNotReady("new"))
  }

  @Test("until a level is chosen a mailbox is made as at Maximum, for a new chat only")
  func unchosenLevel() async throws {
    try await linkTo(main: true)
    for id in ["old", "new"] { try await chat(id) }
    try await markNew("new")
    let minter = DeviceMinter(
      roots: OwnRoots(conversations: db.conversations, groupMembers: db.groupMembers),
      transport: transport, store: db.deviceStore, outbox: outbox, directory: db.devices,
      closer: FakeCloser(),
      anonymity: FixedAnonymity(isOn: false), levelChosen: { false }, pairIsMailbox: { _ in true })

    #expect(try await minter.mintAll() == 1)
    #expect(transport.conversations == ["new"])
  }

  @Test("below Maximum a chat with no DID of ours, or with one that is no mailbox, is ready")
  func readyBelowMaximum() async throws {
    try await linkTo(main: true)
    try await chat("c1")
    let setups = ChatSetups(
      store: db.deviceStore, anonymity: FixedAnonymity(isOn: false), isMailbox: { _ in false })

    #expect(await setups.observeNotReady().first { _ in true } == [])
    #expect(!(await setups.isNotReady("c1")))
    // Nor one the list does not name yet
    try await fileDevice(of: "c1")
    #expect(!(await setups.isNotReady("c1")))
  }

  @Test("below Maximum a chat whose mailbox the list does not name stays in setup until it does")
  func unnamedMailboxBelowMaximum() async throws {
    try await linkTo(main: true)
    try await chat("c1")
    try await fileDevice(of: "c1")
    // A wait the lowered level has not dropped yet keeps nothing back once the list names the DID
    try await db.deviceStore.holdFirstWrite("did:mb:c1", until: 1)
    let setups = ChatSetups(
      store: db.deviceStore, anonymity: FixedAnonymity(isOn: false),
      isMailbox: { $0 == "did:mb:c1" })
    var values = setups.observe("c1").makeAsyncIterator()
    #expect(await values.next() == .some(.beingSetUp))
    #expect(await setups.observeNotReady().first { _ in true } == ["c1"])
    #expect(await setups.isNotReady("c1"))

    try await nameDevice(of: "c1")

    #expect(await values.next() == .some(nil))
    #expect(!(await setups.isNotReady("c1")))
  }

  @Test("the line says the chat is being set up with its DID, and goes once the DID is named")
  func goesWithTheDid() async throws {
    try await linkTo(main: true)
    try await chat("c1")
    let setups = ChatSetups(
      store: db.deviceStore, anonymity: FixedAnonymity(isOn: true), isMailbox: { _ in true })
    var values = setups.observe("c1").makeAsyncIterator()
    #expect(await values.next() == .some(.notSetUp))

    try await fileDevice(of: "c1")
    #expect(await values.next() == .some(.beingSetUp))
    try await nameDevice(of: "c1")

    #expect(await values.next() == .some(nil))
  }

  @Test("a linked device counts no chat that moves, the main device does")
  func linkedCountsNoMove() async throws {
    try await chat("c1")
    let store = MailboxStore(database: db.database)
    var progress = store.observeProgress().makeAsyncIterator()
    #expect(try await progress.next()?.total == 1)

    try await linkTo(main: true)

    #expect(try await progress.next()?.total == 0)
  }
}

private final class MintingTransport: DeviceLinkTransport {
  private let made = OSAllocatedUnfairLock(initialState: [String]())
  private let kept = OSAllocatedUnfairLock(initialState: [[String]]())
  /// Given the number of DIDs made before this one.
  private let onMint: @Sendable (Int) -> Void
  private let advertiser: (any MediatorAdvertising)?

  init(
    advertiser: (any MediatorAdvertising)? = nil,
    onMint: @escaping @Sendable (Int) -> Void = { _ in }
  ) {
    self.advertiser = advertiser
    self.onMint = onMint
  }

  var conversations: [String] { made.withLock { $0 } }
  var handedOver: [[String]] { kept.withLock { $0 } }

  func deviceDidsKept(_ dids: [String]) {
    kept.withLock { $0.append(dids) }
    advertiser?.advertiseLater(inTurn: dids)
  }

  func mintLinkDid() async -> String? { nil }
  func advertiseLink(_ did: String) async -> Bool { true }
  func mintLinkBundle(ourDid: String) async -> PeerBundle? { nil }
  func mintDeviceDid(conversation: String) async -> String? {
    onMint(made.withLock { $0.count })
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
