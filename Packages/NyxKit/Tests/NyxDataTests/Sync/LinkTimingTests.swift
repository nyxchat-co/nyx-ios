import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import Testing
import os

@testable import NyxData
@testable import NyxPersistence

/// The waits of a linked device at Maximum: before the sweep takes the link pair for a report, before
/// the first write from a new mailbox, and after the pair was up.
@Suite(.timeLimit(.minutes(1)))
struct LinkTimingTests {
  private static let hour: Int64 = 60 * 60 * 1_000
  private static let start: Int64 = 1_700_000_000_000

  private struct Mailboxes: IsolatedMailboxes {
    let maximum = OSAllocatedUnfairLock(initialState: true)

    func isIsolated(_ ourDid: String) async -> Bool {
      maximum.withLock { $0 } && ourDid.hasPrefix("did:mb:")
    }

    func isolatedDid(ofConversation conversationId: String) async throws -> String? { nil }
  }

  private let wall = OSAllocatedUnfairLock(initialState: LinkTimingTests.start)

  private func advance(_ millis: Int64) { wall.withLock { $0 += millis } }

  private func sweep(_ times: MailboxMoveTimes, overdue: Bool = true) -> LinkReportSweep {
    let since = Self.start
    return LinkReportSweep(
      overdue: { overdue ? (pair: "did:mb:link", since: since) : nil }, times: times,
      draw: { $0.lowerBound })
  }

  /// Looks once a minute, the first a minute after the session opened; the minute the pair was due
  /// at, or nil.
  private func firstDue(_ sweep: LinkReportSweep, minutes: Int) async -> Int? {
    for minute in 1...minutes where await sweep.due(openFor: .seconds(60 * minute)) != nil {
      return minute
    }
    return nil
  }

  @Test("the pair is due once a report was overdue for the drawn hour of open app")
  func dueAfterTheWait() async {
    #expect(await firstDue(sweep(.inMemory()), minutes: 90) == 60)
  }

  @Test("a session counts for ten minutes of the wait, and one used up is due after minutes")
  func shortSessions() async throws {
    let times = MailboxMoveTimes.inMemory()
    for _ in 0..<6 {
      #expect(await firstDue(sweep(times), minutes: 5) == nil)
    }
    #expect(try times.due("device_report_wait_ms") == 1)

    #expect(await firstDue(sweep(times), minutes: 5) == 2)
  }

  @Test(
    "a session is ten minutes old before the pair is due for a wait that was not yet used up",
    arguments: [(1, 2), (300_000, 10)] as [(Int64, Int)])
  func ageAtAStretch(left: Int64, minute: Int) async {
    let kept = MailboxMoveTimes.inMemory(["device_report_wait_ms": left])

    #expect(await firstDue(sweep(kept), minutes: 20) == minute)
  }

  @Test("time between two looks in which the app did not run is not counted")
  func suspendedTime() async throws {
    let times = MailboxMoveTimes.inMemory()
    let sweep = sweep(times)

    _ = await sweep.due(openFor: .seconds(60))
    _ = await sweep.due(openFor: .seconds(10 * 60 * 60))

    #expect(await sweep.due(openFor: .seconds(10 * 60 * 60 + 60)) == nil)
    // Ten minutes for each of the two stretches, of the hour that is drawn
    #expect(try times.due("device_report_wait_ms") == 40 * 60 * 1_000)
  }

  @Test("an app back from the background is open a while before the pair is due")
  func backFromTheBackground() async {
    let sweep = sweep(.inMemory(["device_report_wait_ms": 1]))

    #expect(await sweep.due(openFor: .seconds(10 * 60 * 60)) == nil)
    var due: Int?
    for minute in 1...20 where due == nil {
      if await sweep.due(openFor: .seconds(10 * 60 * 60 + 60 * minute)) != nil { due = minute }
    }

    #expect(due == 2)
  }

  @Test("with no report overdue the wait is drawn again")
  func nothingOverdue() async throws {
    let times = MailboxMoveTimes.inMemory(["device_report_wait_ms": 1])

    #expect(await sweep(times, overdue: false).due(openFor: .seconds(20 * 60)) == nil)

    #expect(try times.due("device_report_wait_ms") == 0)
  }

  /// Whether `did` is held while the work of a link-up of `mailbox` runs.
  private func held(
    _ waits: FirstWriteWait, _ did: String, in mailbox: String, swept: Bool = false,
    opened: Bool = false
  ) async -> Bool {
    await MailboxReach.$current.withValue(MailboxReach(mailbox: mailbox)) {
      await SweptLinkUp.$active.withValue(swept) {
        await OpenedLinkUp.$active.withValue(opened) { await waits.holds(did) }
      }
    }
  }

  @Test(
    "a new mailbox is held for the drawn hours and until a link-up that may write, then asks once",
    arguments: [false, true])
  func firstWrite(opening: Bool) async throws {
    let db = try TestDatabase()
    let clock = ManualClock(wallMillis: Self.start)
    let routes = Mailboxes()
    let waits = FirstWriteWait(
      store: db.deviceStore, isolated: routes, clock: clock, draw: { $0.lowerBound })

    try await waits.begin(["did:mb:new", "did:peer:plain"])
    #expect(await waits.holds("did:mb:new"))
    #expect(!(await waits.holds("did:peer:plain")))

    clock.advance(by: .milliseconds(Int(2 * Self.hour) - 1))
    // A list that names it again draws no new time
    try await waits.begin(["did:mb:new"])
    #expect(await waits.release() == 1)
    #expect(await waits.owed().isEmpty)

    // Nor before the hours are over, whatever dialled
    #expect(await held(waits, "did:mb:new", in: "did:mb:new", swept: true))
    clock.advance(by: .milliseconds(1))
    #expect(await waits.release() == nil)
    #expect(await waits.owed() == ["did:mb:new"])

    // A wake, a redial and the link-up of another mailbox leave it held
    #expect(await held(waits, "did:mb:new", in: "did:mb:new"))
    #expect(await held(waits, "did:mb:new", in: "did:mb:other", swept: true))
    #expect(await waits.holds("did:mb:new"))

    #expect(
      !(await held(waits, "did:mb:new", in: "did:mb:new", swept: !opening, opened: opening)))
    #expect(!(await waits.holds("did:mb:new")))
    #expect(await waits.release() == nil)
    #expect(await waits.owed() == ["did:mb:new"])

    await waits.asked("did:mb:new")
    #expect(await waits.owed().isEmpty)
  }

  @Test("a mailbox the person asked for waits no hours, and is owed its link once")
  func asked() async throws {
    let db = try TestDatabase()
    let waits = FirstWriteWait(
      store: db.deviceStore, isolated: Mailboxes(), clock: ManualClock(wallMillis: Self.start),
      draw: { $0.lowerBound })
    try await waits.begin(["did:mb:new", "did:mb:later"])
    try await db.deviceStore.noteSetupAsked("did:mb:new", at: Self.start)
    try await db.deviceStore.noteSetupAsked("did:mb:later", at: Self.start)
    var owed = db.deviceStore.observeAskedFirstWrites().makeAsyncIterator()
    #expect(try await owed.next() == [])

    // Asked for after a list had named it, and asked for before one did
    try await waits.hasten("did:mb:new")
    #expect(try await owed.next() == ["did:mb:new"])
    try await waits.begin(["did:mb:fresh"])
    try await db.deviceStore.noteSetupAsked("did:mb:asked", at: Self.start)
    try await waits.begin(["did:mb:asked"])

    #expect(try await db.deviceStore.firstWrite("did:mb:asked") == 0)
    #expect(try await db.deviceStore.firstWrite("did:mb:later") != 0)
    #expect(await waits.awaitingLinkUp() == ["did:mb:new", "did:mb:asked"])
  }

  @Test("a level lowered ends the wait of a new mailbox at once")
  func firstWriteBelowMaximum() async throws {
    let db = try TestDatabase()
    let routes = Mailboxes()
    let waits = FirstWriteWait(
      store: db.deviceStore, isolated: routes, clock: ManualClock(wallMillis: Self.start))
    try await waits.begin(["did:mb:new"])

    routes.maximum.withLock { $0 = false }

    #expect(!(await waits.holds("did:mb:new")))
    #expect(await waits.release() == nil)
    #expect(try await db.deviceStore.firstWrite("did:mb:new") == nil)
  }

  private func quiet(
    lastUp: Int64, pending: Bool = false, maximum: Bool = true,
    times: MailboxMoveTimes = .inMemory()
  ) -> LinkPairQuiet {
    let wall = wall
    return LinkPairQuiet(
      pairs: { ["did:mb:link"] }, lastUp: { _ in lastUp }, hitPending: { _ in pending },
      times: times, anonymity: FixedAnonymity(isOn: maximum), now: { wall.withLock { $0 } },
      draw: { $0.lowerBound })
  }

  @Test("the pair is busy while a wake for it waits and for the drawn minutes after it was up")
  func busy() async {
    let recent = quiet(lastUp: Self.start)
    #expect(await recent.busy())
    #expect(await quiet(lastUp: 0, pending: true).busy())
    #expect(!(await quiet(lastUp: 0).busy()))

    advance(10 * 60 * 1_000)

    #expect(!(await recent.busy()))
  }

  @Test("a ready mailbox keeps the app off the pair for three sessions, and a wake dials nothing")
  func mintWaits() async {
    let pair = quiet(lastUp: 0, pending: true)
    pair.sessionStarted()
    #expect(await pair.held().isEmpty)

    pair.mintWaits()
    for _ in 0..<2 {
      pair.sessionStarted()
      pair.mintWaits()
    }
    #expect(await pair.held() == ["did:mb:link"])
    #expect(!(await pair.busy()))

    pair.sessionStarted()
    #expect(await pair.held().isEmpty)
    #expect(await pair.busy())

    pair.mintWaits()
    pair.release()
    #expect(await pair.held().isEmpty)
  }

  @Test("a new mailbox leaves the pair alone for the drawn minutes, at Maximum only")
  func held() async {
    let times = MailboxMoveTimes.inMemory()
    let pair = quiet(lastUp: 0, times: times)
    #expect(await pair.held().isEmpty)

    pair.hold()
    #expect(await pair.held() == ["did:mb:link"])
    #expect(await quiet(lastUp: 0, maximum: false, times: times).held().isEmpty)

    advance(10 * 60 * 1_000)
    #expect(await pair.held().isEmpty)
  }
}
