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

  private func fetch() -> FetchHistoryUseCase {
    FetchHistoryUseCase(requests: asker, sessions: sessions, archive: archive)
  }

  /// Fetches while the main device's user is taken to have confirmed: the fake session is paired
  /// once it is dialled, and moves on when told.
  private func fetching(_ receiver: FakeTransferReceiver) async -> HistoryFetchOutcome {
    let use = fetch()
    async let outcome = use.fetch()
    await waitUntil { receiver.calls.contains(.connect("lan-qr")) }
    receiver.emit(.confirmed)
    return await outcome
  }

  @Test(
    "the code the main device answers is dialled in link mode, the history filed and the main device told"
  )
  func linkedFilesTheHistory() async throws {
    asker.reply = .done(JSONObject(["qr": .string("lan-qr")]))
    let receiver = FakeTransferReceiver()
    receiver.setPairing()
    sessions.enqueue(receiver)

    let outcome = await fetching(receiver)

    #expect(outcome == .done)
    #expect(asker.asked == [Ask.history])
    #expect(sessions.skipSasCalls == [true])
    #expect(receiver.calls.contains(.connect("lan-qr")))
    #expect(receiver.calls.contains(.sendImported))
    #expect(archive.restored == 1)
  }

  @Test("a history that cannot be filed is not acknowledged")
  func unfiledHistoryIsNotAcknowledged() async throws {
    archive.restoreResult = .failed(.io(cause: nil))
    asker.reply = .done(JSONObject(["qr": .string("lan-qr")]))
    let receiver = FakeTransferReceiver()
    receiver.setPairing()
    sessions.enqueue(receiver)

    #expect(await fetching(receiver) == .failed)
    #expect(!receiver.calls.contains(.sendImported))
    #expect(receiver.calls.contains(.cancel))
  }

  @Test("the outcome says why no history came")
  func outcomes() async throws {
    asker.reply = .noMainDevice
    #expect(await fetch().fetch() == .noMainDevice)

    asker.reply = .timedOut
    #expect(await fetch().fetch() == .mainAway)

    asker.reply = .failed("failed")
    #expect(await fetch().fetch() == .notOnNetwork)

    asker.reply = .done(JSONObject(["qr": .string("lan-qr")]))
    let unreachable = FakeTransferReceiver()
    unreachable.failConnect(with: .unreachable)
    sessions.enqueue(unreachable)
    #expect(await fetch().fetch() == .notOnNetwork)

    let broken = FakeTransferReceiver()
    broken.failConnect(with: .peerClosed)
    sessions.enqueue(broken)
    #expect(await fetch().fetch() == .failed)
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

  func askOnce(_ op: String, args: JSONObject, timeout: Duration) async -> RootRequests.Reply {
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

private final class RecordingLinkArchive: LinkArchive {
  private struct State {
    var created = 0
    var restored = 0
    var restoreResult: BackupResult<BackupSummary> = .success(
      BackupSummary(records: 1, rows: 1, mediaFiles: 0, bytes: 1))
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  var created: Int { state.withLock { $0.created } }
  var restored: Int { state.withLock { $0.restored } }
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

  func restoreHistory(input: any ArchiveByteSource, key: SecretBytes) async -> BackupResult<
    BackupSummary
  > {
    state.withLock { $0.restored += 1 }
    return state.withLock { $0.restoreResult }
  }
}
