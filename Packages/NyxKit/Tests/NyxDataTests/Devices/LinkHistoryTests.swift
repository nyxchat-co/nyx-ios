import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxData

/// The optional history transfer of linking and the code a linked device hands to its main device:
/// both ends over fake sessions and a scripted `ask`.
@Suite(.timeLimit(.minutes(1)))
struct LinkHistoryTests {
  private let storage: TestDatabase
  private let sessions = FakeTransferSessions()
  private let archive = RecordingLinkArchive()
  private let asker = ScriptedAsker()

  init() throws {
    storage = try TestDatabase()
    historyAsker.arrival = arrival
  }

  private func makeLinked() async throws {
    try await storage.deviceStore.putOwnDevice(
      OwnDeviceRecord(
        id: "main", name: "Phone", platform: "android", main: true, linkOurDid: "o",
        linkPeerDid: "p"))
  }

  // MARK: The main device

  @Test(
    "the main device listens in link mode, files the history to the stream and waits for the ack")
  func mainServesInLinkMode() async throws {
    let sender = FakeTransferSender(qr: "lan-qr")
    let sink = FakeArchiveSink()
    sender.setPairing(sink: sink)
    sender.setImported(true)
    sessions.enqueue(sender)
    let server = HistoryServer(
      sessions: sessions, archive: archive, directory: storage.devices)

    let qr = await server.open()
    sender.emit(.confirmed)

    #expect(qr == "lan-qr")
    #expect(sessions.skipSasCalls == [true])
    #expect(await waitUntil { sender.calls.contains(.cancel) })
    #expect(archive.created == 1)
  }

  @Test("a linked device serves no history and starts no session")
  func linkedDeviceServesNothing() async throws {
    try await makeLinked()
    let server = HistoryServer(
      sessions: sessions, archive: archive, directory: storage.devices)

    #expect(await server.open() == nil)
    #expect(sessions.senders.isEmpty)
  }

  @Test("one transfer runs at a time, and a main device with no LAN answers nothing")
  func oneAtATime() async throws {
    let first = FakeTransferSender()
    sessions.enqueue(first)
    let server = HistoryServer(
      sessions: sessions, archive: archive, directory: storage.devices)

    #expect(await server.open() != nil)
    #expect(await server.open() == nil)
    first.cancel()

    let noLan = FakeTransferSessions()
    let failing = FakeTransferSender()
    failing.failOpen(with: .noNetwork)
    noLan.enqueue(failing)
    let other = HistoryServer(sessions: noLan, archive: archive, directory: storage.devices)
    #expect(await other.open() == nil)
    #expect(failing.calls.contains(.cancel))
  }

  // MARK: The linked device

  private let historyAsker = ScriptedHistoryAsker()
  private let arrival = MemoryHistoryArrival()
  private let workHold = BackupWorkHold()
  private let clock = ManualClock(wallMillis: 10_000_000)
  private let applied = OSAllocatedUnfairLock(initialState: 0)

  private func fetch(_ timer: TestClock = TestClock()) -> FetchHistoryUseCase {
    FetchHistoryUseCase(
      requests: historyAsker, sessions: sessions, archive: archive, arrival: arrival,
      applyParked: { [applied] in applied.withLock { $0 += 1 } }, workHold: workHold, clock: clock,
      timer: timer)
  }

  private func attempt(
    _ use: FetchHistoryUseCase, byPerson: Bool = true, mayDial: Bool = true
  ) async -> HistoryFetchOutcome {
    await use.fetch(
      answerWithin: .seconds(20), byPerson: byPerson, mayDial: { mayDial }, onReceiving: {})
  }

  private static let code = RootRequests.Reply.done(JSONObject(["qr": .string("lan-qr")]))

  private func pairedReceiver() -> FakeTransferReceiver {
    let receiver = FakeTransferReceiver()
    receiver.setPairing()
    sessions.enqueue(receiver)
    return receiver
  }

  /// One try during which the main device's user is taken to have confirmed: the fake session is
  /// paired once it is dialled, and moves on when told.
  private func fetching(_ use: FetchHistoryUseCase, _ receiver: FakeTransferReceiver) async
    -> HistoryFetchOutcome
  {
    async let outcome = attempt(use)
    await waitUntil { receiver.calls.contains(.connect("lan-qr")) }
    receiver.emit(.confirmed)
    return await outcome
  }

  @Test(
    "the code the main device answers is dialled, the connection closed once all is here, the history filed and marked"
  )
  func linkedFilesTheHistory() async throws {
    historyAsker.reply = Self.code
    let receiver = pairedReceiver()
    archive.onRestore = { [workHold] in (workHold.isActive, receiver.calls.contains(.cancel)) }

    let outcome = await fetching(fetch(), receiver)

    #expect(outcome == .done)
    #expect(sessions.skipSasCalls == [true])
    #expect(archive.restored == 1)
    #expect(archive.seen?.held == true)
    #expect(archive.seen?.closedEarly == false)
    #expect(receiver.calls.contains(.cancel))
    #expect(!receiver.calls.contains(.sendImported))
    #expect(applied.withLock { $0 } == 1)
    #expect(try !arrival.isOwed())
    #expect(try arrival.ask() == nil)
    #expect(!workHold.isActive)
  }

  @Test("a history that cannot be filed has not arrived")
  func unfiledHistoryHasNotArrived() async throws {
    archive.restoreResult = .failed(.io(cause: nil))
    historyAsker.reply = Self.code
    let receiver = pairedReceiver()

    #expect(await fetching(fetch(), receiver) == .failed)
    #expect(receiver.calls.contains(.cancel))
    #expect(try arrival.isOwed())
    #expect(!workHold.isActive)
  }

  @Test("an ask with no answer stands, for a person it is hurried, and hours later it is repeated")
  func anAskStands() async throws {
    historyAsker.reply = nil
    let use = fetch()

    #expect(await attempt(use, byPerson: false) == .mainAway)
    #expect(await attempt(use, byPerson: false) == .mainAway)
    #expect(historyAsker.asked == [false])
    #expect(historyAsker.hurried == 0)

    #expect(await attempt(use) == .mainAway)
    #expect(historyAsker.hurried == 1)

    clock.advance(by: .seconds(7 * 60 * 60))
    #expect(await attempt(use) == .mainAway)
    #expect(historyAsker.asked == [false, true])
  }

  @Test("a main device out of reach is dialled under the same code, with no second ask")
  func redialsTheSameCode() async throws {
    historyAsker.reply = Self.code
    let unreachable = FakeTransferReceiver()
    unreachable.failConnect(with: .unreachable)
    sessions.enqueue(unreachable)
    let use = fetch()

    #expect(await attempt(use) == .unreachable)
    let receiver = pairedReceiver()
    #expect(await fetching(use, receiver) == .done)
    #expect(historyAsker.asked.count == 1)
  }

  @Test("a code that lapsed while it was dialled is not kept: the next try asks for another")
  func aLapsedCodeIsNotKept() async throws {
    historyAsker.reply = Self.code
    let receiver = pairedReceiver()
    let timer = TestClock()
    let use = fetch(timer)
    async let first = attempt(use)
    await waitUntil { receiver.calls.contains(.awaitChannel) }
    timer.advance(by: .seconds(TransferTiming.qrTtlSeconds))
    receiver.fail(with: .unreachable)
    #expect(await first == .unreachable)

    failsToConnect()
    #expect(await attempt(use) == .unreachable)

    #expect(historyAsker.asked.count == 2)
  }

  @Test("the erase drops the code that is held for another dial")
  func eraseDropsTheHeldCode() async throws {
    historyAsker.reply = Self.code
    failsToConnect()
    let use = fetch()
    #expect(await attempt(use) == .unreachable)

    await use.forget()
    failsToConnect()
    #expect(await attempt(use) == .unreachable)

    #expect(historyAsker.asked.count == 2)
  }

  @Test("a code nobody listens under is dropped and another asked for, once")
  func aRefusedCodeIsAskedForAgain() async throws {
    historyAsker.reply = Self.code
    for _ in 0..<2 {
      let refusing = FakeTransferReceiver()
      refusing.failConnect(with: .refused)
      sessions.enqueue(refusing)
    }

    #expect(await attempt(fetch()) == .notOnNetwork)

    #expect(historyAsker.asked.count == 2)
    #expect(sessions.receivers.count == 2)
  }

  @Test("once nothing may be dialled the code is kept for the next try, which asks for none")
  func aCodeIsKeptUndialled() async throws {
    historyAsker.reply = Self.code
    let use = fetch()

    #expect(await attempt(use, mayDial: false) == .mainAway)
    #expect(sessions.receivers.isEmpty)

    let receiver = pairedReceiver()
    #expect(await fetching(use, receiver) == .done)
    #expect(historyAsker.asked.count == 1)
  }

  @Test("a history there is no room for says so")
  func noRoom() async throws {
    archive.restoreResult = .failed(.noSpace)
    historyAsker.reply = Self.code

    #expect(await fetching(fetch(), pairedReceiver()) == .noSpace)
    #expect(try arrival.isOwed())
  }

  /// The next dial does not reach the main device.
  private func failsToConnect() {
    let unreachable = FakeTransferReceiver()
    unreachable.failConnect(with: .unreachable)
    sessions.enqueue(unreachable)
  }

  @Test("a device on no local network asks for nothing and dials nothing")
  func noLocalNetwork() async throws {
    sessions.setOnNetwork(false)
    historyAsker.reply = Self.code

    #expect(await attempt(fetch()) == .notOnNetwork)
    await fetch().askNow()
    #expect(historyAsker.asked.isEmpty)
    #expect(sessions.receivers.isEmpty)
  }

  @Test("the outcome says why no history came")
  func outcomes() async throws {
    historyAsker.mainDevice = false
    #expect(await attempt(fetch()) == .noMainDevice)

    historyAsker.mainDevice = true
    historyAsker.reply = .failed("failed")
    #expect(await attempt(fetch()) == .notOnNetwork)

    historyAsker.reply = Self.code
    let broken = FakeTransferReceiver()
    broken.failConnect(with: .peerClosed)
    sessions.enqueue(broken)
    #expect(await attempt(fetch()) == .failed)
  }

  @Test(
    "a try that is cancelled, as by a lock, closes the connection and holds the session no more")
  func cancelClosesTheConnection() async throws {
    historyAsker.reply = Self.code
    let receiver = pairedReceiver()
    let use = fetch()
    let attempt = Task { await self.attempt(use) }
    await waitUntil { receiver.calls.contains(.connect("lan-qr")) }

    attempt.cancel()

    #expect(await waitUntil { receiver.calls.contains(.cancel) })
    _ = await attempt.value
    #expect(!workHold.isActive)
    #expect(try arrival.isOwed())
  }

  // MARK: The word code

  @Test("a linked device hands a typed code to the main device and learns what came of it")
  func relaysTheCode() async throws {
    try await makeLinked()
    let relay = relay()

    asker.reply = .done(JSONObject(["conv": .string("c1")]))
    #expect(await relay.isLinked())
    #expect(await relay.take(words: "a b c") == .taken)
    #expect(asker.asked == [Ask.takeCode])
    #expect(asker.lastArgs?.optNonEmptyString("code") == "a b c")

    asker.reply = .timedOut
    #expect(await relay.take(words: "a b c") == .mainAway)

    asker.reply = .failed("failed")
    #expect(await relay.take(words: "a b c") == .refused)
  }

  @Test("a linked device asks the main device for a code to show, a scan and a group")
  func relaysTheRoots() async throws {
    try await makeLinked()
    let relay = relay()

    asker.reply = .done(JSONObject(["code": .string("qr-text")]))
    #expect(await relay.showCode() == .code("qr-text"))
    #expect(await relay.scan(text: "{qr}") == .taken)
    #expect(await relay.createGroup(name: "Team") == .taken)
    let invite = IncomingGroupInvite(
      groupId: "g1", inviterGroupDid: "did:inviter", inviterPairwiseDid: "did:ana",
      inviterName: "Ana", nonce: "n", receivedAt: 1, id: "row-here", groupName: "Team")
    #expect(await relay.acceptGroup(invite) == .taken)
    // The invite is named by what both devices hold; `group_id` stays the row, as 1.0 sends it
    #expect(asker.lastArgs?.optString("group_id") == "row-here")
    #expect(asker.lastArgs?.optString("group") == "g1")
    #expect(asker.lastArgs?.optString("inviter") == "did:inviter")
    #expect(await relay.inviteToGroup(id: "g1", pairwiseDid: "did:peer:ana") == .taken)

    #expect(asked() == [Ask.showCode, Ask.takeCode, Ask.createGroup, Ask.acceptGroup])
    asker.reply = .failed("failed")
    #expect(await relay.showCode() == .failed)
    #expect(await relay.createGroup(name: "Team") == .refused)
  }

  @Test("an ask the main device keeps to itself is told apart from one it could not do")
  func namesAMainOnlyAnswer() async throws {
    try await makeLinked()
    let relay = relay()

    asker.reply = .failed("main-only")
    #expect(await relay.showCode() == .mainOnly)
    #expect(await relay.take(words: "a b c") == .mainOnly)
    #expect(await relay.createGroup(name: "Team") == .mainOnly)
    let invite = IncomingGroupInvite(
      groupId: "g1", inviterGroupDid: "did:inviter", inviterPairwiseDid: "did:ana",
      inviterName: "Ana", nonce: "n", receivedAt: 1, id: "row-here", groupName: "Team")
    #expect(await relay.acceptGroup(invite) == .mainOnly)
    #expect(await relay.inviteToGroup(id: "g1", pairwiseDid: "did:peer:ana") == .mainOnly)

    asker.reply = .failed("stale")
    #expect(await relay.inviteToGroup(id: "g1", pairwiseDid: "did:peer:ana") == .clocksDiffer)
  }

  private func relay() -> MainDeviceCodeRelay {
    MainDeviceCodeRelay(requests: asker, directory: storage.devices)
  }

  private func asked() -> [String] { Array(asker.asked.prefix(4)) }

  @Test("the main device and a one-device account take codes themselves")
  func mainTakesItself() async throws {
    let relay = relay()

    #expect(!(await relay.isLinked()))
  }
}

private final class ScriptedAsker: MainDeviceAsking {
  private struct State {
    var reply: RootRequests.Reply = .noMainDevice
    var asked: [String] = []
    var lastArgs: JSONObject?
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  var reply: RootRequests.Reply {
    get { state.withLock { $0.reply } }
    set { state.withLock { $0.reply = newValue } }
  }
  var asked: [String] { state.withLock { $0.asked } }
  var lastArgs: JSONObject? { state.withLock { $0.lastArgs } }

  func askOnce(
    _ op: String, args: JSONObject, timeout: Duration,
    later: (@Sendable (RootRequests.Reply) async -> Void)?
  ) async -> RootRequests.Reply {
    await ask(op, args: args, timeout: timeout)
  }

  func ask(_ op: String, args: JSONObject, timeout: Duration) async -> RootRequests.Reply {
    state.withLock {
      $0.asked.append(op)
      $0.lastArgs = args
      return $0.reply
    }
  }
}

private final class ScriptedHistoryAsker: HistoryAsking {
  private struct State {
    var reply: RootRequests.Reply?
    var mainDevice = true
    var asked: [Bool] = []
    var hurried = 0
  }

  private let state = OSAllocatedUnfairLock(initialState: State())
  private let kept = OSAllocatedUnfairLock<(any HistoryArrival)?>(initialState: nil)

  /// What `historyAnswer` returns; nil is no answer.
  var reply: RootRequests.Reply? {
    get { state.withLock { $0.reply } }
    set { state.withLock { $0.reply = newValue } }
  }
  var mainDevice: Bool {
    get { state.withLock { $0.mainDevice } }
    set { state.withLock { $0.mainDevice = newValue } }
  }
  /// `byPerson` of each ask that was made.
  var asked: [Bool] { state.withLock { $0.asked } }
  var hurried: Int { state.withLock { $0.hurried } }
  /// Where an ask is kept, as `RootRequests` keeps it.
  var arrival: (any HistoryArrival)? {
    get { kept.withLock { $0 } }
    set { kept.withLock { $0 = newValue } }
  }

  func askForHistory(byPerson: Bool, nowMs: Int64) async throws -> Bool {
    guard mainDevice else { return false }
    state.withLock { $0.asked.append(byPerson) }
    try arrival?.setAsk(HistoryAsk(id: "ask", at: nowMs))
    return true
  }

  func hurryHistory() async {
    state.withLock { $0.hurried += 1 }
  }

  func historyAnswer(timeout: Duration) async -> (reply: RootRequests.Reply, age: Duration)? {
    reply.map { ($0, .zero) }
  }
}

private final class RecordingLinkArchive: LinkArchive {
  private struct State {
    var created = 0
    var restored = 0
    var seen: (held: Bool, closedEarly: Bool)?
    var onRestore: (@Sendable () -> (Bool, Bool))?
    var restoreResult: BackupResult<BackupSummary> = .success(
      BackupSummary(records: 1, rows: 1, mediaFiles: 0, bytes: 1))
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  var created: Int { state.withLock { $0.created } }
  var restored: Int { state.withLock { $0.restored } }
  var seen: (held: Bool, closedEarly: Bool)? { state.withLock { $0.seen } }
  /// Read before all of the history is taken.
  var onRestore: (@Sendable () -> (Bool, Bool))? {
    get { state.withLock { $0.onRestore } }
    set { state.withLock { $0.onRestore = newValue } }
  }
  var restoreResult: BackupResult<BackupSummary> {
    get { state.withLock { $0.restoreResult } }
    set { state.withLock { $0.restoreResult = newValue } }
  }

  func createLink(key: [UInt8]) async -> BackupResult<Data> { .success(Data()) }

  func restoreLink(_ archive: Data, key: [UInt8]) async -> BackupResult<BackupSummary> {
    .failed(.io(cause: nil))
  }

  func createHistory(output: any ArchiveByteSink, key: SecretBytes) async -> BackupResult<
    BackupSummary
  > {
    state.withLock { $0.created += 1 }
    return .success(BackupSummary(records: 1, rows: 1, mediaFiles: 0, bytes: 1))
  }

  func restoreHistory(
    input: any ArchiveByteSource, key: SecretBytes, onTaken: @Sendable () -> Void
  ) async -> BackupResult<
    BackupSummary
  > {
    let before = onRestore?()
    state.withLock {
      $0.restored += 1
      $0.seen = before.map { (held: $0.0, closedEarly: $0.1) }
    }
    onTaken()
    return state.withLock { $0.restoreResult }
  }
}
