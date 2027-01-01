import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxData
@testable import NyxPersistence

/// When a linked device's report of a DID it made leaves: at a drawn time, one at a time with a
/// drawn gap, on a link-up of the link pair that the sweep dialled. nyx-android's report cases of
/// `SyncOutboxTest`.
@Suite(.timeLimit(.minutes(1)))
struct KeyReportTests {
  private static let link = "did:mb:link"
  private static let plainLink = "did:peer:link-ours"
  private static let peerLink = "did:peer:link-theirs"
  private static let start: Int64 = 1_700_000_000_000

  /// Mailboxes are the DIDs that start with `did:mb:`, at every level.
  private struct Routes: SyncRoutes {
    let maximum = OSAllocatedUnfairLock(initialState: true)

    func perConversation() async -> Bool { maximum.withLock { $0 } }

    func isIsolated(_ ourDid: String) async -> Bool {
      maximum.withLock { $0 } && ourDid.hasPrefix("did:mb:")
    }

    func isMailbox(_ ourDid: String) async -> Bool { ourDid.hasPrefix("did:mb:") }

    func isolatedDid(ofConversation conversationId: String) async throws -> String? { nil }

    func pair(of device: OwnDeviceRecord, conversationId: String) async throws -> (
      our: String, peer: String
    )? { nil }

    func conversation(from: String, to: String) async throws -> String? { nil }

    func conversation(ofPeer peerDid: String) async -> String? { nil }
  }

  private let db: TestDatabase
  private let wire = ScriptedControlWire()
  private let store: SyncStore
  private let clock = ManualClock(wallMillis: KeyReportTests.start)
  private let routes = Routes()

  init() throws {
    db = try TestDatabase()
    store = SyncStore(database: db.database)
  }

  private func outbox(
    draw: @escaping @Sendable (ClosedRange<Int64>) -> Int64 = { $0.lowerBound }
  ) -> SyncOutbox {
    SyncOutbox(
      store: store, devices: db.deviceStore, conversations: db.conversations,
      contacts: db.contacts, wire: wire, draw: draw, routes: routes, clock: clock)
  }

  private func pair(_ link: String = KeyReportTests.link) async throws {
    try await db.deviceStore.putOwnDevice(
      OwnDeviceRecord(
        id: "d1", name: "Phone", platform: "ios", main: true, linkOurDid: link,
        linkPeerDid: Self.peerLink))
  }

  private func report(_ name: String, mailbox: Bool = true) -> DeviceKeys {
    DeviceKeys(
      root: "did:peer:\(name)", did: mailbox ? "did:mb:\(name)" : "did:peer:\(name)-device",
      ik: Data([4]), mailbox: mailbox, bundles: [])
  }

  /// What the minter does with a DID it made.
  private func keep(_ name: String, mailbox: Bool = true, in outbox: SyncOutbox) async throws {
    let keys = report(name, mailbox: mailbox)
    try await outbox.keep(
      DeviceRecord(rootDid: keys.root, deviceDid: keys.did, ik: keys.ik, thisDevice: true),
      reports: [keys], madeFor: name)
  }

  /// A link-up of the link pair that the sweep dialled.
  private func linkUp(_ outbox: SyncOutbox) async {
    await SweptLinkUp.$active.withValue(true) { await otherLinkUp(outbox) }
  }

  /// One a wake, a send of the person or a redial brought.
  private func otherLinkUp(_ outbox: SyncOutbox) async {
    await outbox.flush(mailbox: Self.link, authenticatedAt: clock.currentTimeMillis)
  }

  private func hours(_ count: Int) -> Duration { .seconds(count * 60 * 60) }

  /// A link pair with one report queued for each of `names`.
  private func waiting(
    _ names: [String],
    draw: @escaping @Sendable (ClosedRange<Int64>) -> Int64 = { $0.lowerBound }
  ) async throws -> SyncOutbox {
    try await pair()
    let outbox = outbox(draw: draw)
    for name in names { try await keep(name, in: outbox) }
    return outbox
  }

  private var reports: [String] {
    wire.sent.map(\.envelope).filter { $0.contains("device-keys") }
  }

  @Test(
    "a report of a new mailbox waits the time drawn for it, which stays on this phone",
    arguments: [(false, 3), (true, 24)])
  func drawnTime(longest: Bool, wait: Int) async throws {
    let outbox = try await waiting(["r1"]) { longest ? $0.upperBound : $0.lowerBound }

    clock.advance(by: hours(wait) - .milliseconds(1))
    await linkUp(outbox)
    #expect(reports.isEmpty)

    clock.advance(by: .milliseconds(1))
    await linkUp(outbox)

    #expect(reports.count == 1)
    #expect(!reports.joined().contains("kept_report_at"))
    // Filled to one size, which the frame around it only adds to
    #expect(reports.joined().utf8.count > LinkItems.reportBytes)
  }

  @Test("a report of this device's closings waits as a report of its keys does")
  func closings() async throws {
    try await pair()
    let outbox = outbox()
    await outbox.queueLinking(
      LinkItems.closings(DidClosings(account: nil, link: nil, rows: [Data([1])])), send: .later)

    // Neither a sign-out nor a leave waits for it
    #expect(await outbox.owedCount(deviceId: "d1") == 0)
    await linkUp(outbox)
    #expect(wire.sent.isEmpty)

    clock.advance(by: hours(3))
    await linkUp(outbox)

    #expect(wire.sent.count == 1)
    #expect(wire.sent.map(\.envelope).joined().utf8.count > LinkItems.reportBytes)
  }

  @Test(
    "one report leaves a pair, and the next one only a gap later",
    arguments: [WireResult.acked, .refused, .unconfirmed])
  func gap(answer: WireResult) async throws {
    let outbox = try await waiting(["r1", "r2"])
    wire.answer(answer)
    clock.advance(by: hours(24))

    await linkUp(outbox)
    await linkUp(outbox)
    #expect(reports.count == 1)

    clock.advance(by: hours(6) - .milliseconds(1))
    await linkUp(outbox)
    #expect(reports.count == 1)

    clock.advance(by: .milliseconds(1))
    await linkUp(outbox)
    #expect(reports.count == 2)
  }

  @Test("the report is drawn among those whose time has come, not the oldest first")
  func drawnOrder() async throws {
    // The last of the due ones, and the shortest of every wait
    let outbox = try await waiting(["r1", "r2"]) {
      $0.lowerBound == 0 ? $0.upperBound : $0.lowerBound
    }
    clock.advance(by: hours(3))

    await linkUp(outbox)

    #expect(reports.count == 1)
    #expect(reports.joined().contains("did:mb:r2"))
  }

  @Test("no other link-up carries a report, and the sweep's first one of a process does")
  func onlyTheSweepCarries() async throws {
    _ = try await waiting(["r1"])
    clock.advance(by: hours(24))
    let started = outbox()

    await started.flush()
    await otherLinkUp(started)
    #expect(reports.isEmpty)

    await linkUp(started)
    #expect(reports.count == 1)
  }

  @Test("a report is overdue from its time, or from the gap after the last one, for the sweep")
  func overdue() async throws {
    let outbox = try await waiting(["r1", "r2"])
    #expect(await outbox.overdueReport() == nil)

    clock.advance(by: hours(3))
    let first = await outbox.overdueReport()
    #expect(first?.pair == Self.link)
    #expect(first?.since == Self.start + 3 * 60 * 60 * 1_000)

    await linkUp(outbox)
    #expect(await outbox.overdueReport() == nil)

    clock.advance(by: hours(6))
    #expect(await outbox.overdueReport()?.since == clock.currentTimeMillis)
  }

  @Test("a report the person asked for waits for no hour and no gap, and starts none")
  func asked() async throws {
    let outbox = try await waiting(["r1", "r2"])

    #expect(try await outbox.releaseReports("did:mb:r2"))
    #expect(try await !outbox.releaseReports("did:mb:none"))
    await outbox.sendAsked()

    #expect(reports.count == 1)
    #expect(reports.joined().contains("did:mb:r2"))
    #expect(!reports.joined().contains("kept_report"))
    // The other one keeps its own time, and no gap holds it from then on
    clock.advance(by: hours(3))
    await linkUp(outbox)
    #expect(reports.count == 2)
  }

  @Test("a report asked for is not sent as it is kept, and any link-up carries it")
  func keptAsked() async throws {
    try await pair()
    routes.maximum.withLock { $0 = false }
    let outbox = outbox()
    let keys = report("r1")
    try await outbox.keep(
      DeviceRecord(rootDid: keys.root, deviceDid: keys.did, ik: keys.ik, thisDevice: true),
      reports: [keys], madeFor: "r1", asked: true)
    #expect(reports.isEmpty)
    routes.maximum.withLock { $0 = true }

    await otherLinkUp(outbox)

    #expect(reports.count == 1)
  }

  @Test("a report queued with a clock that ran ahead still leaves once the clock is set back")
  func clockSetBack() async throws {
    try await pair()
    let outbox = outbox()
    let ahead = Double(Self.start) / 1_000 + 10 * 24 * 60 * 60
    clock.setWall(Date(timeIntervalSince1970: ahead))
    try await keep("r1", in: outbox)
    clock.setWall(Date(timeIntervalSince1970: Double(Self.start) / 1_000))
    // The time of ten days ahead is none a draw gives, so it is drawn again from here
    await linkUp(outbox)
    #expect(reports.isEmpty)

    clock.advance(by: hours(3))
    await linkUp(outbox)

    #expect(reports.count == 1)
  }

  @Test("a session becoming ready on the link pair carries no report")
  func sessionReady() async throws {
    let outbox = try await waiting(["r1"])
    try await db.deviceStore.putThisDevice(
      DeviceRecord(
        rootDid: "did:peer:r9", deviceDid: Self.peerLink, ik: Data([1]), ownerDeviceId: "d1"))
    clock.advance(by: hours(3))

    await outbox.sessionReady(ourDid: Self.link, peerDid: Self.peerLink)

    #expect(reports.isEmpty)
  }

  @Test("at Maximum a queued report of a DID that is no mailbox does not leave, however late")
  func noMailboxNoReport() async throws {
    try await pair()
    let outbox = outbox()
    try await keep("r1", mailbox: false, in: outbox)

    clock.advance(by: hours(24))
    // Nor is a link brought up for it
    #expect(await outbox.overdueReport() == nil)
    await linkUp(outbox)
    clock.advance(by: hours(200))
    await otherLinkUp(outbox)
    await linkUp(outbox)

    #expect(reports.isEmpty)
  }

  @Test("a report of no mailbox still queued as the level goes up goes nowhere, and its DID goes")
  func plainReportDroppedOnRaise() async throws {
    try await pair()
    routes.maximum.withLock { $0 = false }
    let outbox = outbox()
    // The pair has no session yet: both reports stay queued
    wire.answer(.noSession)
    try await keep("r1", mailbox: false, in: outbox)
    try await keep("r2", in: outbox)
    await outbox.queueLinking(
      LinkItems.closings(DidClosings(account: nil, link: nil, rows: [Data([1])])), send: .later)
    routes.maximum.withLock { $0 = true }
    wire.answer(.acked)
    wire.reset()

    // The pass at connect drops it, whatever it may send itself
    await outbox.flush()
    #expect(try await db.deviceStore.thisDevices().map(\.deviceDid) == ["did:mb:r2"])
    clock.advance(by: hours(200))
    await linkUp(outbox)
    await otherLinkUp(outbox)
    // One report a gap: the other of the two that stayed
    clock.advance(by: hours(200))
    await linkUp(outbox)

    #expect(!reports.joined().contains("did:peer:r1-device"))
    #expect(reports.joined().contains("did:mb:r2"))
    // The closings name no DID of their own, and are kept with what may be told
    #expect(wire.sent.map(\.envelope).joined().contains(#""t":"closings""#))
    #expect(try await store.pending(deviceId: "d1", conversationId: nil).isEmpty)
  }

  @Test(
    "at Maximum what a move queued leaves on a link-up of the sweep, or days late, and on no other",
    arguments: [false, true])
  func movedListsWaitForTheSweep(late: Bool) async throws {
    try await db.deviceStore.putOwnDevice(
      OwnDeviceRecord(
        id: "d1", name: "Tablet", platform: "ios", main: false, linkOurDid: Self.link,
        linkPeerDid: Self.peerLink))
    let outbox = outbox()
    let list = OwnList(root: "did:peer:r", blob: Data([1]))
    let ring = RingGift(callee: "did:peer:c", token: Data(count: 32))
    #expect(
      await outbox.queueFor(
        deviceId: "d1",
        items: [LinkItems.lists(OwnLists(lists: [list], spares: [])), RingItems.item(ring)],
        send: .swept))

    await outbox.flush()
    await outbox.flush(.linking)
    await otherLinkUp(outbox)
    #expect(wire.sent.isEmpty)
    // A sign-out and a link do not wait for it
    #expect(await outbox.nothingOwedTo(deviceId: "d1"))

    if late {
      clock.advance(by: hours(120))
      await otherLinkUp(outbox)
    } else {
      await linkUp(outbox)
    }

    // One frame for the root, one for the token
    #expect(wire.sent.count == 2)
    #expect(!wire.sent.map(\.envelope).joined().contains("kept_for_sweep"))
  }

  @Test("at Maximum a link pair that is no mailbox carries no report, whatever runs")
  func pairThatIsNoMailbox() async throws {
    try await pair(Self.plainLink)
    let outbox = outbox()
    try await keep("r1", in: outbox)
    clock.advance(by: hours(24 * 10))

    await outbox.flush()
    await outbox.flush(.linking)
    await outbox.flush(.unaskedLinking)
    await outbox.flush(.conversation(Conversation.noteToSelfSyncId))
    await outbox.linkPairHeard()

    #expect(reports.isEmpty)
  }

  @Test(
    "a report late by the drawn days leaves on any link-up of the pair",
    arguments: [(false, 72), (true, 120)])
  func lateReport(longest: Bool, late: Int) async throws {
    let outbox = try await waiting(["r1"]) {
      longest && $0 == SyncOutbox.reportLate ? $0.upperBound : $0.lowerBound
    }
    // It could go 3 h after it was queued, and counts as late from then
    clock.advance(by: hours(3 + late) - .milliseconds(1))
    await otherLinkUp(outbox)
    #expect(reports.isEmpty)

    clock.advance(by: .milliseconds(1))
    await otherLinkUp(outbox)

    #expect(reports.count == 1)
  }

  @Test("a report made at Maximum keeps its time and its gap when the level is lowered")
  func loweredLevel() async throws {
    try await pair()
    let outbox = outbox()
    for name in ["r1", "r2"] { try await keep(name, in: outbox) }
    routes.maximum.withLock { $0 = false }

    await outbox.flush()
    #expect(reports.isEmpty)

    clock.advance(by: hours(3))
    await outbox.flush()
    await outbox.flush()
    #expect(reports.count == 1)

    clock.advance(by: hours(6))
    await outbox.flush()
    #expect(reports.count == 2)
  }

  @Test("below Maximum a report that names a mailbox waits, and any other leaves at once")
  func belowMaximum() async throws {
    try await pair()
    routes.maximum.withLock { $0 = false }
    let outbox = outbox()
    try await keep("r1", mailbox: false, in: outbox)
    try await keep("r2", in: outbox)

    #expect(reports.count == 1)
    #expect(reports.joined().contains("did:peer:r1-device"))
    #expect(!reports.joined().contains("did:mb:r2"))
  }

  @Test(
    "a queued report with no time, or with one no draw gives, gets one",
    arguments: [nil, Int64(100 * 24 * 60 * 60 * 1_000)])
  func timeIsDrawnOnRead(beyond: Int64?) async throws {
    let outbox = try await waiting([])
    var body = LinkItems.deviceKeys(report("r1")).encoded()
    if let beyond { body.put("kept_report_at", Self.start + beyond) }
    try await store.enqueue(
      deviceId: "d1", kind: SyncKind.deviceKeys.rawValue, conversationId: nil,
      body: try #require(body.serialized()), now: Self.start, replacing: false)

    await linkUp(outbox)
    #expect(reports.isEmpty)

    clock.advance(by: hours(3))
    await linkUp(outbox)
    #expect(reports.count == 1)
  }

  @Test("a report still waiting does not hold a sign-out or a link")
  func aWaitingReportIsNotOwed() async throws {
    let outbox = try await waiting(["r1"])

    #expect(await outbox.nothingOwedTo(deviceId: "d1"))
  }
}
