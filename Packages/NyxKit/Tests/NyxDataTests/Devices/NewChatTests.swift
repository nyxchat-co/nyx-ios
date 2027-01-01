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
  private let wire = ScriptedControlWire()

  init() throws {
    db = try TestDatabase()
    outbox = SyncOutbox(
      store: SyncStore(database: db.database), devices: db.deviceStore,
      conversations: db.conversations, contacts: db.contacts, wire: wire,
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
      anonymity: anonymity, levelChosen: { true }, isMailbox: { !$0.hasPrefix("did:peer:") })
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

  @Test("a report at Maximum says its DID is a mailbox, closes it and is admitted")
  func reportAtMaximum() async throws {
    try await linkTo(main: true)
    try await chat("c1", at: 1)
    try await markNew("c1")
    // The wire takes nothing, so the report stays in the outbox, where it is read
    wire.answer(.held)

    #expect(try await minter(maximum: true).mintAll() == 1)

    let pending = try await SyncStore(database: db.database).pending(deviceId: "d1")
    let keys = try #require(
      try pending.lazy.compactMap {
        SyncItem.decode(try JSONObject(parsing: $0.body)).flatMap(LinkItems.deviceKeys(of:))
      }.first)
    #expect(keys.mailbox)
    #expect(keys.close == FakeCloser.closing(keys.did))
    // What the main device asks of it, once this one has given it any closing
    let book = ClosingStore(database: db.database)
    try await book.put(
      DeviceClosingRecord(
        did: "did:earlier", ownDeviceId: "d1", via: "did:root",
        sig: FakeCloser.closing("did:earlier"), account: false, link: false))
    let main = DeviceClosings(
      devices: db.deviceStore, closings: book, closer: FakeCloser(), accountDid: { nil },
      outbox: { [outbox] in outbox })
    #expect(try await main.admits(ownDeviceId: "d1", keys))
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
      anonymity: FixedAnonymity(isOn: false), levelChosen: { true }, isMailbox: { _ in true })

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
      store: db.deviceStore, anonymity: FixedAnonymity(isOn: line.maximum),
      isMailbox: { _ in true }, session: GatedSession(open: true)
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
      store: db.deviceStore, anonymity: FixedAnonymity(isOn: true), isMailbox: { _ in true },
      session: GatedSession(open: true))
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
      session: GatedSession(open: true),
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
      store: db.deviceStore, anonymity: FixedAnonymity(isOn: true), isMailbox: { _ in true },
      session: GatedSession(open: true))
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
      isMailbox: { $0 != "l-ours" })

    #expect(try await minter.pending() == 0)
    #expect(try await minter.mintAll() == 0)
    #expect(transport.conversations.isEmpty)
    #expect(
      await ChatSetups(
        store: db.deviceStore, anonymity: FixedAnonymity(isOn: true), isMailbox: { _ in true },
        session: GatedSession(open: true)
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
      anonymity: FixedAnonymity(isOn: false), levelChosen: { false }, isMailbox: { _ in true })

    #expect(try await minter.mintAll() == 1)
    #expect(transport.conversations == ["new"])
  }

  @Test("below Maximum a chat with no DID of ours, or with one that is no mailbox, is ready")
  func readyBelowMaximum() async throws {
    try await linkTo(main: true)
    try await chat("c1")
    let setups = ChatSetups(
      store: db.deviceStore, anonymity: FixedAnonymity(isOn: false), isMailbox: { _ in false },
      session: GatedSession(open: true))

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
      isMailbox: { $0 == "did:mb:c1" }, session: GatedSession(open: true))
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
      store: db.deviceStore, anonymity: FixedAnonymity(isOn: true), isMailbox: { _ in true },
      session: GatedSession(open: true))
    var values = setups.observe("c1").makeAsyncIterator()
    #expect(await values.next() == .some(.notSetUp))

    try await fileDevice(of: "c1")
    #expect(await values.next() == .some(.beingSetUp))
    try await nameDevice(of: "c1")

    #expect(await values.next() == .some(nil))
  }

  struct Opening: Sendable, CustomTestStringConvertible {
    var maximum: Bool
    var mailbox: Bool
    var shows: ChatSetup?

    var testDescription: String {
      "\(maximum ? "at" : "below") Maximum, \(mailbox ? "a mailbox" : "no mailbox")"
    }
  }

  @Test(
    "a chat opened before Navia can tell a mailbox says nothing, and says it once the session is open",
    arguments: [
      Opening(maximum: false, mailbox: false, shows: nil),
      Opening(maximum: false, mailbox: true, shows: .beingSetUp),
      // The line of a chat that waits for its turn hangs on the pair with the main device
      Opening(maximum: true, mailbox: false, shows: .notSetUp),
      Opening(maximum: true, mailbox: true, shows: .beingSetUp),
    ])
  func openedBeforeTheSession(opening: Opening) async throws {
    try await linkTo(main: true)
    try await chat("c1")
    if opening.maximum { try await markNew("c1") } else { try await fileDevice(of: "c1") }
    let session = GatedSession()
    let isOpen = OSAllocatedUnfairLock(initialState: false)
    let askedClosed = TestGate()
    let mailbox = opening.mailbox
    let setups = ChatSetups(
      store: db.deviceStore, anonymity: FixedAnonymity(isOn: opening.maximum),
      isMailbox: { _ in
        if isOpen.withLock({ $0 }) { return mailbox }
        askedClosed.open()
        return nil
      }, session: session)
    var values = setups.observe("c1").makeAsyncIterator()
    try await askedClosed.wait()

    isOpen.withLock { $0 = true }
    session.gate.open()

    // The first thing told is what holds with Navia open
    #expect(await values.next() == .some(opening.shows))
  }

  @Test("the chats not set up are read again once the session is open, and one read waits for it")
  func readAgainOnceOpen() async throws {
    try await linkTo(main: true)
    try await chat("c1")
    try await fileDevice(of: "c1")
    let session = GatedSession()
    let isOpen = OSAllocatedUnfairLock(initialState: false)
    let askedClosed = OSAllocatedUnfairLock(initialState: 0)
    let both = TestGate()
    let setups = ChatSetups(
      store: db.deviceStore, anonymity: FixedAnonymity(isOn: false),
      isMailbox: { _ in
        if isOpen.withLock({ $0 }) { return false }
        if askedClosed.withLock({ count in
          count += 1
          return count == 2
        }) {
          both.open()
        }
        return nil
      }, session: session)
    var lists = setups.observeNotReady().makeAsyncIterator()
    // Not a target while it cannot be told
    #expect(await lists.next() == ["c1"])
    async let one = setups.isNotReady("c1")
    try await both.wait()

    isOpen.withLock { $0 = true }
    session.gate.open()

    #expect(await lists.next() == [])
    let isNotReady = await one
    #expect(!isNotReady)
  }

  /// What a chat is asked for with, over `clock` for the times and `sleeper` for the wait.
  private func asking(
    maximum: Bool = true, mailbox: Bool = true,
    clock: ManualClock = ManualClock(wallMillis: 10_000),
    sleeper: TestClock = TestClock()
  ) -> ChatSetups {
    let minter = minter(maximum: true)
    let waits = FirstWriteWait(store: db.deviceStore, isolated: EveryMailbox(), clock: clock)
    return ChatSetups(
      store: db.deviceStore, anonymity: FixedAnonymity(isOn: maximum), isMailbox: { _ in mailbox },
      session: GatedSession(open: true),
      asking: { ChatSetups.Asking(minter: minter, waits: waits) }, clock: clock, sleeper: sleeper)
  }

  @Test("a chat is asked for once the main device keeps reports, and then waits for its answer")
  func asked() async throws {
    try await linkTo(main: true)
    try await chat("c1")
    let sleeper = TestClock()
    let setups = asking(sleeper: sleeper)
    #expect(!(await setups.offersAsk()))
    #expect(!(await setups.ask("c1")))
    #expect(transport.conversations.isEmpty)
    try await db.deviceStore.noteMainHoldsUnmoved()
    #expect(await setups.offersAsk())
    var values = setups.observe("c1").makeAsyncIterator()
    #expect(await values.next() == .some(.notSetUp))

    #expect(await setups.ask("c1"))

    #expect(transport.conversations == ["c1"])
    #expect(try await db.deviceStore.isSetupAsked("did:mb:device-1"))
    #expect(await values.next() == .some(.settingUp))
    // Two minutes for an answer
    await sleeper.waitForSleepers(1)
    #expect(sleeper.nextDeadline == .at(.milliseconds(120_000)))
    sleeper.advance(by: .milliseconds(120_000))
    #expect(await values.next() == .some(.waitingForMain))
  }

  @Test("a hidden chat that was opened is asked for as any other")
  func asksInAHiddenChat() async throws {
    try await linkTo(main: true)
    try await chat("c1", hidden: true)
    try await db.deviceStore.noteMainHoldsUnmoved()

    #expect(await asking().ask("c1"))

    #expect(transport.conversations == ["c1"])
    #expect(try await db.deviceStore.isSetupAsked("did:mb:device-1"))
  }

  @Test("at Maximum a DID that is no mailbox is not told of or used: a mailbox takes its place")
  func replacesAPlainDid() async throws {
    try await linkTo(main: true)
    try await chat("c1")
    try await db.deviceStore.noteMainHoldsUnmoved()
    // Made below Maximum, its report still queued
    let plain = "did:peer:2.EzPlainDevice"
    let root = "did:peer:2.EzMec1"
    try await db.deviceStore.putThisDevice(
      DeviceRecord(rootDid: root, deviceDid: plain, ik: Data([1]), thisDevice: true))
    let queued = DeviceKeys(root: root, did: plain, ik: Data([1]), mailbox: false, bundles: [])
    try await SyncStore(database: db.database).enqueue(
      deviceId: "d1", kind: SyncKind.deviceKeys.rawValue, conversationId: nil,
      body: try #require(LinkItems.deviceKeys(queued).encoded().serialized()), now: 1,
      replacing: false)

    #expect(await asking().ask("c1"))

    #expect(transport.discarded == [plain])
    #expect(try await db.deviceStore.thisDevices().map(\.deviceDid) == ["did:mb:device-1"])
    let sent = wire.sent.map(\.envelope).joined()
    #expect(!sent.contains(plain))
    #expect(sent.contains("did:mb:device-1") && sent.contains(#""mailbox":true"#))
  }

  @Test("a chat whose ask is on its way says it is being set up before its DID is made")
  func settingUpFromTheTap() async throws {
    try await linkTo(main: true)
    try await chat("c1")
    try await db.deviceStore.noteMainHoldsUnmoved()
    let held = AsyncStream<Void>.makeStream()
    let setups = asking()
    var values = setups.observe("c1").makeAsyncIterator()
    #expect(await values.next() == .some(.notSetUp))
    transport.hold(held.stream)
    let ask = Task { await setups.ask("c1") }

    #expect(await values.next() == .some(.settingUp))
    // A second press is the first one's
    #expect(await setups.ask("c1"))
    #expect(try await db.deviceStore.thisDevices().isEmpty)
    // Leaving the chat takes none of it back
    ask.cancel()
    held.continuation.finish()

    #expect(await ask.value)
    #expect(transport.conversations == ["c1"])
  }

  @Test(
    "nothing is offered below Maximum, nor where the link pair is no mailbox",
    arguments: [(false, true), (true, false)])
  func offersNothing(maximum: Bool, mailbox: Bool) async throws {
    try await linkTo(main: true)
    try await chat("c1")
    try await db.deviceStore.noteMainHoldsUnmoved()
    let setups = asking(maximum: maximum, mailbox: mailbox)

    #expect(!(await setups.offersAsk()))
    #expect(!(await setups.ask("c1")))
    #expect(transport.conversations.isEmpty)
  }

  @Test(
    "a closed word is marked for its chat, the offer apart, and its mark goes with the chat",
    arguments: [true, false])
  func shownOnce(offer: Bool) async throws {
    try await chat("c1")
    let setups = asking()
    #expect(!(await setups.isShown("c1", offer: offer)))

    await setups.shown("c1", offer: offer)
    await setups.shown("gone", offer: offer)

    #expect(await setups.isShown("c1", offer: offer))
    #expect(!(await setups.isShown("c1", offer: !offer)))
    try await db.deviceStore.pruneNewChats()
    #expect(await setups.isShown("c1", offer: offer))
    #expect(!(await setups.isShown("gone", offer: offer)))
  }

  @Test("a DID a newer list names no more is forgotten, and one it never named stays")
  func droppedDid() async throws {
    try await chat("c1")
    let root = "did:peer:2.EzMec1"
    try await fileDevice(of: "c1")
    func list(_ version: UInt32, _ devices: [String]) -> Data {
      FakeDeviceVerifier.blob(root: root, version: version, devices: devices)
    }
    // The held list does not name it: it may still be on its way there
    try await db.deviceStore.putList(
      DeviceListRecord(rootDid: root, own: true, version: 1, tag: "a", blob: list(1, [])))
    #expect(
      try await db.deviceStore.forgetDroppedDid(root: root, version: 2, blob: list(2, [])) == nil)
    try await nameDevice(of: "c1")
    // No newer than the one held
    #expect(
      try await db.deviceStore.forgetDroppedDid(root: root, version: 1, blob: list(1, [])) == nil)

    let dropped = try await db.deviceStore.forgetDroppedDid(
      root: root, version: 2, blob: list(2, []))

    #expect(dropped == "did:mb:c1")
    #expect(try await db.deviceStore.thisDevices().isEmpty)
  }

  @Test("a chat mailbox that no device row names is closed on a linked device, and no other")
  func closesUnnamed() async throws {
    try await linkTo(main: true)
    try await chat("c1")
    try await fileDevice(of: "c1")
    let store = MailboxStore(database: db.database)
    for row in [
      MailboxRecord(did: "did:mb:c1", conversation: "c1", wakeKey: Data([1])),
      MailboxRecord(did: "did:mb:lost", conversation: "c1", wakeKey: Data([2])),
      MailboxRecord(did: "did:mb:pair", wakeKey: Data([3])),
      MailboxRecord(did: "did:mb:moving", conversation: "c1", wakeKey: Data([4]), movesTo: "x"),
    ] { try await store.insert(row) }

    try await minter(maximum: true).closeUnnamed()

    #expect(transport.discarded == ["did:mb:lost"])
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

private struct EveryMailbox: IsolatedMailboxes {
  func isIsolated(_ ourDid: String) async -> Bool { ourDid.hasPrefix("did:mb:") }
  func isolatedDid(ofConversation conversationId: String) async throws -> String? { nil }
}

private final class MintingTransport: DeviceLinkTransport {
  private let made = OSAllocatedUnfairLock(initialState: [String]())
  private let kept = OSAllocatedUnfairLock(initialState: [[String]]())
  /// Given the number of DIDs made before this one.
  private let onMint: @Sendable (Int) -> Void
  private let advertiser: (any MediatorAdvertising)?
  private let gone = OSAllocatedUnfairLock(initialState: [String]())
  private let gate = OSAllocatedUnfairLock(initialState: AsyncStream<Void>?.none)

  /// Keeps the next mint waiting until `stream` ends.
  func hold(_ stream: AsyncStream<Void>) { gate.withLock { $0 = stream } }

  var discarded: [String] { gone.withLock { $0 } }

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

  func discardDeviceDid(_ did: String) async { gone.withLock { $0.append(did) } }

  func mintLinkDid() async -> String? { nil }
  func advertiseLink(_ did: String) async -> Bool { true }
  func mintLinkBundle(ourDid: String) async -> PeerBundle? { nil }
  func mintDeviceDid(conversation: String) async -> String? {
    if let held = gate.withLock({ $0 }) { for await _ in held {} }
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

/// A session that is open once the test says so.
private struct GatedSession: SessionOpenWaiting {
  let gate = TestGate()

  init(open: Bool = false) {
    if open { gate.open() }
  }

  func waitUntilSessionOpen() async throws { try await gate.wait() }
}
