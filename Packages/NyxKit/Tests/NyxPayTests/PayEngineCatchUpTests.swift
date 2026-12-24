import Foundation
import NyxDomain
import NyxFoundation
import NyxNetwork
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxPay

/// The marks of the chats that nothing else would ask for: a new month, a restore, a first batch.
@Suite(.timeLimit(.minutes(1)))
struct PayEngineCatchUpTests {
  static let january = PayEpoch(id: "2027-01")!
  static let secondOfJanuary = january.startMillis + 30 * 3_600_000

  let wallet: PayTestDatabase
  let sleeps = SleepLog()
  let due = OSAllocatedUnfairLock(initialState: Int64(0))
  let isUp = OSAllocatedUnfairLock(initialState: true)
  let preferences = InMemoryAutoDownloadPreferences()

  init() throws {
    wallet = try PayTestDatabase()
  }

  private func give(_ count: Int) async throws {
    try await wallet.store.addTokens(
      epoch: Self.january.id, tokens: (0..<count).map { Data("token-\($0)".utf8) })
  }

  private func engine(
    now: Int64 = secondOfJanuary, main: ScriptedFundSender, mailbox: ScriptedFundSender? = nil,
    _ chats: PayActiveChat...
  ) -> PayEngine {
    engine(
      clock: { now }, sleep: { [sleeps] in await sleeps.record($0) }, main: main, mailbox: mailbox,
      chats)
  }

  private func engine(
    clock: @escaping @Sendable () -> Int64,
    sleep: @escaping @Sendable (Duration) async throws -> Void,
    main: ScriptedFundSender, mailbox: ScriptedFundSender? = nil, _ chats: [PayActiveChat]
  ) -> PayEngine {
    let issuer = PayIssuer(
      store: wallet.store, keys: FixedKeys(document: nil), blinding: FakeBlinding(),
      transport: PayIssueTransport(routes: { [] }), sources: [], preferences: preferences,
      nowMillis: clock)
    let routing = mailbox.map { sender in
      PayMailboxRouting(socket: { _ in .unknown }, client: { _ in sender })
    }
    let month = PayEpoch(unixMillis: clock())
    let session = MediatorSession(
      nonce: "n", features: [.pay],
      pay: .init(enforce: true, epoch: month.id, nextFrom: month.id + "-25", aheadMillis: 0))
    return PayEngine(
      store: wallet.store, issuer: issuer, session: { session },
      lapse: PayLapse(preferences: preferences),
      funder: PayFunder(
        store: wallet.store, client: main, routing: routing,
        currentEpoch: { PayEpoch(unixMillis: clock()) }),
      preferences: preferences, nowMillis: clock, sleep: sleep,
      jitter: { $0.upperBound },
      renewal: PayMailboxRenewal(
        isUp: { [isUp] _ in isUp.withLock { $0 } },
        dueAt: { [due] did in did == "mailbox" ? due.withLock { $0 } : nil },
        setDue: { [due] _, at in due.withLock { $0 = at } }),
      chats: { since in
        let month = PayEpoch(unixMillis: clock())
        #expect([month, month.previous].map(\.startMillis).contains(since))
        return chats
      })
  }

  @Test(
    "a session in a new month marks both sides of each active chat once, with no mark of last month"
  )
  func newMonth() async throws {
    try await give(100)
    let main = ScriptedFundSender([.answers([.ok, .already, .ok])])
    let engine = engine(
      main: main, PayActiveChat(own: "own-1", peers: ["peer-1"]),
      PayActiveChat(own: "own-2", peers: []))

    await engine.sessionOpened()
    await waitUntil { main.sent.count == 1 }
    await engine.markChats()

    #expect(main.sent.map { $0.map(\.did) } == [["own-1", "peer-1", "own-2"]])
    #expect(try await wallet.store.freshCount(epoch: Self.january.id) == 98)
  }

  @Test("tokens are left for new contacts, and the most recent chats go first")
  func reserve() async throws {
    try await give(PayEngine.chatReserve + 2)
    let main = ScriptedFundSender([.answers([.ok, .ok])])

    await engine(
      main: main, PayActiveChat(own: "new", peers: ["new-peer"]),
      PayActiveChat(own: "old", peers: ["old-peer"])
    ).markChats()

    #expect(main.sent.map { $0.map(\.did) } == [["new", "new-peer"]])
  }

  @Test("on the first day of a month the marks wait up to ten minutes, and frames keep a gap")
  func spread() async throws {
    try await give(200)
    let main = ScriptedFundSender([
      .answers(Array(repeating: .ok, count: 64)), .answers(Array(repeating: .ok, count: 7)),
    ])

    await engine(
      now: Self.january.startMillis + 1, main: main,
      PayActiveChat(own: "own", peers: (0..<70).map { "peer-\($0)" })
    ).markChats()

    #expect(main.sent.map(\.count) == [64, 7])
    #expect(await sleeps.values == [.milliseconds(PayEngine.catchUpSpread), PayEngine.frameGap])
  }

  @Test("a session open when the month turns marks its chats for the new month, with no reconnect")
  func monthTurns() async throws {
    try await give(100)
    let midnight = Self.january.startMillis
    let now = OSAllocatedUnfairLock(initialState: midnight - 90 * 60_000)
    let turnedAt = OSAllocatedUnfairLock(initialState: [Int64]())
    let main = ScriptedFundSender([.answers([.ok, .ok])])
    let engine = engine(
      clock: { now.withLock { $0 } },
      sleep: { duration in
        let at = now.withLock {
          $0 += duration.wholeMilliseconds
          return $0
        }
        if at > midnight + PayEngine.catchUpSpread {
          await waitUntil { main.sent.count == 1 }
          throw CancellationError()
        }
      },
      main: main, [PayActiveChat(own: "own", peers: ["peer"])])

    await engine.followMonths { turnedAt.withLock { $0.append(now.withLock { $0 }) } }
    // Waits for the pass that is writing its marks down
    await engine.markChats()

    #expect(main.sent.map { $0.map(\.did) } == [["own", "peer"]])
    #expect(turnedAt.withLock { $0 } == [midnight + PayEngine.catchUpSpread])
    #expect(try await wallet.store.isFunded(PayMark(did: "own", kind: .in), epoch: Self.january.id))
  }

  @Test("mailboxes open when the month turns are not marked together, after last month's renewal")
  func mailboxesAtTheTurn() async throws {
    try await give(100)
    due.withLock { $0 = Self.january.startMillis - 1 }
    let mailbox = ScriptedFundSender([.answers([.ok, .ok])])

    await engine(
      now: Self.january.startMillis + 1, main: ScriptedFundSender([]), mailbox: mailbox,
      PayActiveChat(own: "mailbox", peers: ["peer"])
    ).renewMailbox("mailbox")

    #expect(await sleeps.values == [.milliseconds(PayEngine.mailboxSpread - 1)])
  }

  @Test("a mailbox chat is marked on its own link alone, at a time of its own")
  func mailboxChat() async throws {
    try await give(100)
    let main = ScriptedFundSender([])
    let mailbox = ScriptedFundSender([.answers([.ok, .ok])])
    let engine = engine(
      main: main, mailbox: mailbox, PayActiveChat(own: "mailbox", peers: ["peer"]))

    await engine.markChats()
    #expect(mailbox.sent.isEmpty)
    await engine.renewMailbox("mailbox")

    #expect(main.sent.isEmpty)
    #expect(mailbox.sent.map { $0.map(\.did) } == [["peer", "mailbox"]])
    #expect(await sleeps.values == [.milliseconds(PayEngine.mailboxSpread - 1)])
    #expect(due.withLock { $0 } == 0, "the row keeps the time of the renewal")
  }

  @Test(
    "a phone restored in the last week of a month marks its chats for both months, with no marks in the backup"
  )
  func restoredPhone() async throws {
    let december = PayEpoch(id: "2026-12")!
    try await give(100)
    try await wallet.store.addTokens(
      epoch: december.id, tokens: (0..<100).map { Data("december-\($0)".utf8) })
    let main = ScriptedFundSender([.answers([.already, .already]), .answers([.ok, .ok])])

    await engine(
      now: Self.january.startMillis - 5 * 24 * 3_600_000, main: main,
      PayActiveChat(own: "own-1", peers: []), PayActiveChat(own: "own-group", peers: [])
    ).sessionOpened()

    #expect(
      main.sent.map { Set($0.map(\.did)) } == [["own-1", "own-group"], ["own-1", "own-group"]])
    for epoch in [december.id, Self.january.id] {
      #expect(try await wallet.store.isFunded(PayMark(did: "own-1", kind: .in), epoch: epoch))
    }
    #expect(try await wallet.store.freshCount(epoch: december.id) == 100)
  }

  @Test(
    "a mailbox whose link is down at its time is marked by the first link after it, in the last week too",
    arguments: [secondOfJanuary, january.startMillis - 5 * 24 * 3_600_000])
  func linkDownAtItsTime(start: Int64) async throws {
    try await wallet.store.addTokens(
      epoch: PayEpoch(unixMillis: start).id, tokens: (0..<100).map { Data("token-\($0)".utf8) })
    let now = OSAllocatedUnfairLock(initialState: start)
    let mailbox = ScriptedFundSender([.answers([.ok, .ok])])
    let clock: @Sendable () -> Int64 = { now.withLock { $0 } }
    let chat = PayActiveChat(own: "mailbox", peers: ["peer"])
    await engine(
      clock: clock,
      sleep: { [isUp] duration in
        now.withLock { $0 += duration.wholeMilliseconds }
        isUp.withLock { $0 = false }
      }, main: ScriptedFundSender([]), mailbox: mailbox, [chat]
    ).renewMailbox("mailbox")
    #expect(mailbox.sent.isEmpty)

    isUp.withLock { $0 = true }
    now.withLock { $0 = PayEpoch(unixMillis: start).next.startMillis - 1 }
    await engine(
      clock: clock, sleep: { [sleeps] in await sleeps.record($0) }, main: ScriptedFundSender([]),
      mailbox: mailbox, [chat]
    ).renewMailbox("mailbox")

    #expect(mailbox.sent.map { $0.map(\.did) } == [["peer", "mailbox"]])
    #expect(await sleeps.values.isEmpty)
  }

  @Test(
    "a mailbox whose time falls in the hold of a batch is marked by the first link after the hold",
    arguments: [-1, 30 * 60_000] as [Int64])
  func timeInTheHold(offset: Int64) async throws {
    try await give(100)
    let now = OSAllocatedUnfairLock(initialState: Self.secondOfJanuary)
    let mailbox = ScriptedFundSender([.answers([.ok, .ok])])
    let engine = engine(
      clock: { now.withLock { $0 } },
      sleep: { duration in now.withLock { $0 += duration.wholeMilliseconds } },
      main: ScriptedFundSender([]), mailbox: mailbox,
      [PayActiveChat(own: "mailbox", peers: ["peer"])])
    try await wallet.store.setCatchUpAt(
      Self.secondOfJanuary + offset, mailbox: "mailbox", epoch: Self.january.id)
    PayMarkHold(preferences: preferences, nowMillis: { Self.secondOfJanuary })
      .start { $0.lowerBound }

    await engine.renewMailbox("mailbox")
    #expect(mailbox.sent.isEmpty)
    now.withLock { $0 = Self.secondOfJanuary + PayMarkHold.shortest }
    await engine.renewMailbox("mailbox")

    #expect(mailbox.sent.map { $0.map(\.did) } == [["peer", "mailbox"]])
  }

  @Test(
    "after a batch a mailbox's time is within a day of the hold in the first week, then within a week or the month",
    arguments: [
      (secondOfJanuary, 24 * 3_600_000),
      (january.startMillis + PayEpoch.earlyMillis + 1, PayEpoch.earlyMillis),
      (january.next.startMillis - 3 * 3_600_000, 2 * 3_600_000),
    ] as [(Int64, Int64)])
  func spreadAfterABatch(now: Int64, spread: Int64) async throws {
    try await give(100)
    PayMarkHold(preferences: preferences, nowMillis: { now }).start { $0.lowerBound }

    await engine(
      now: now, main: ScriptedFundSender([]), mailbox: ScriptedFundSender([]),
      PayActiveChat(own: "mailbox", peers: ["peer"])
    ).renewMailbox("mailbox")

    let at = try await wallet.store.catchUpAt(mailbox: "mailbox", epoch: Self.january.id)
    #expect(at == now + PayMarkHold.shortest + spread - 1)
  }

  @Test("in the last week a mailbox renews before its catch-up waits, not after")
  func renewsBeforeTheWait() async throws {
    let december = PayEpoch(id: "2026-12")!
    try await give(100)
    try await wallet.store.addTokens(
      epoch: december.id, tokens: (0..<100).map { Data("december-\($0)".utf8) })
    try await wallet.store.recordFunded(
      [PayMark(did: "peer", kind: .in)], epoch: december.id, on: .mailbox("mailbox"))
    let lastWeek = Self.january.startMillis - 5 * 24 * 3_600_000
    due.withLock { $0 = lastWeek - 1 }
    let mailbox = ScriptedFundSender([.answers([.ok])])

    // The link goes down during the wait of the catch-up
    await engine(
      clock: { lastWeek }, sleep: { [isUp] _ in isUp.withLock { $0 = false } },
      main: ScriptedFundSender([]), mailbox: mailbox,
      [PayActiveChat(own: "mailbox", peers: ["peer"])]
    ).renewMailbox("mailbox")

    #expect(mailbox.sent.map { $0.map(\.did) } == [["peer"]])
    #expect(
      try await wallet.store.isFunded(PayMark(did: "peer", kind: .in), epoch: Self.january.id))
  }

  @Test("in the last week only the marks of chats still in use renew, the latest chat first")
  func renewsChatsInUse() async throws {
    let december = PayEpoch(id: "2026-12")!
    try await give(100)
    try await wallet.store.recordFunded(
      ["quiet", "peer", "own"].map { PayMark(did: $0, kind: .in) }, epoch: december.id, on: .main)
    let main = ScriptedFundSender([.answers([.ok, .ok])])

    await engine(
      now: Self.january.startMillis - 5 * 24 * 3_600_000, main: main,
      PayActiveChat(own: "own", peers: ["peer"])
    ).sessionOpened()

    #expect(main.sent.map { $0.map(\.did) } == [["own", "peer"]])
  }
}
