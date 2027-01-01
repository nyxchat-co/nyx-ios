import Foundation
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxData

/// The new device's end of a link: filing the snapshot, the DIDs it makes, the link DID it lets go.
@Suite(.timeLimit(.minutes(1)))
struct JoinRestoreTests {
  private static let nonce = String(repeating: "cd", count: 16)

  private let db: TestDatabase
  private let transport = JoinTransport()
  private let outbox: SyncOutbox

  init() throws {
    db = try TestDatabase()
    outbox = SyncOutbox(
      store: SyncStore(database: db.database), devices: db.deviceStore,
      conversations: db.conversations, contacts: db.contacts, wire: ScriptedControlWire(),
      draw: { $0.lowerBound },
      clock: ManualClock(wallMillis: 10_000))
  }

  private func rig(
    level: PrivacyLevel, gate: JoinGate? = nil, stage: JoinStage? = .paired,
    restored: BackupResult<BackupSummary> = .success(
      BackupSummary(records: 1, rows: 1, mediaFiles: 0, bytes: 1)),
    setupComplete: Bool = false, restorePending: Bool = false,
    sleeper: any Clock<Duration> = ContinuousClock()
  ) -> JoinRig {
    let rig = JoinRig(
      db: db, outbox: outbox, transport: transport, env: LevelEnvironment(chosen: level),
      archive: JoinArchive(gate: gate, restored: restored), signer: NamingListSigner(),
      marker: MemoryJoinMarker(stage), setupComplete: setupComplete,
      restorePending: restorePending, sleeper: sleeper)
    // As the process that was paired has it, not the one that comes after it
    rig.progress.set(.idle)
    if stage == .paired { rig.progress.set(.paired) }
    return rig
  }

  private func givenChats(_ count: Int) async throws {
    for number in 1...count {
      try await db.insert(
        conversationRecord(
          id: "c\(number)",
          participants: [
            participant("did:peer:2.EzRoot\(number)", "Me", isCurrentUser: true),
            participant("did:peer:2.EzAna\(number)", "Ana", isCurrentUser: false),
          ]))
    }
  }

  private func givenAPairedMain() async throws {
    try await db.deviceStore.putOwnDevice(
      OwnDeviceRecord(
        id: Self.nonce, name: "Phone", platform: "ios", main: true, linkOurDid: "l-ours",
        linkPeerDid: "l-peer"))
  }

  private var snapshot: SnapshotChunk {
    SnapshotChunker.split(id: "s1", archive: Data(count: 10))[0]
  }

  /// The main device's list of the root of the first chat, which names the DID made for it.
  private var naming: OwnLists {
    let root = "did:peer:2.EzRoot1"
    let dids = (1...transport.conversations.count).map { "did:mb:device-\($0)" }
    return OwnLists(
      lists: [
        OwnList(root: root, blob: FakeDeviceVerifier.blob(root: root, version: 2, devices: dids))
      ], spares: [])
  }

  @Test(
    "a mailbox the main device's list names for the first time is held before it is written from")
  func namedMailboxIsHeld() async throws {
    struct Mailboxes: IsolatedMailboxes {
      func isIsolated(_ ourDid: String) async -> Bool { ourDid.hasPrefix("did:mb:") }
      func isolatedDid(ofConversation conversationId: String) async throws -> String? { nil }
    }
    let join = JoinRig(
      db: db, outbox: outbox, transport: transport, env: LevelEnvironment(chosen: .maximum),
      archive: JoinArchive(
        gate: nil, restored: .success(BackupSummary(records: 1, rows: 1, mediaFiles: 0, bytes: 1))),
      signer: NamingListSigner(), isolated: Mailboxes()
    ).join
    let root = "did:peer:2.EzRoot1"
    try await db.deviceStore.putThisDevice(
      DeviceRecord(rootDid: root, deviceDid: "did:mb:new", ik: Data([1]), thisDevice: true))
    let named = OwnLists(
      lists: [
        OwnList(
          root: root,
          blob: FakeDeviceVerifier.blob(root: root, version: 2, devices: ["did:mb:new"]))
      ], spares: [])

    await join.onLists(named)

    let until = try #require(try await db.deviceStore.firstWrite("did:mb:new"))
    #expect(until >= 10_000 + 2 * 60 * 60 * 1_000)
    #expect(until <= 10_000 + 8 * 60 * 60 * 1_000)
  }

  @Test("at Maximum the join makes no mailbox, and is complete without one")
  func maximumMintsNone() async throws {
    try await givenChats(3)
    try await givenAPairedMain()
    let rig = rig(level: .maximum)

    await rig.join.onSnapshot(snapshot)

    #expect(await waitUntil { rig.progress.step == .done })
    #expect(rig.marker.current == nil)
    #expect(transport.conversations.isEmpty)
  }

  @Test("below Maximum the join is complete once the main device lists this device")
  func standardWaitsForTheList() async throws {
    try await givenChats(3)
    try await givenAPairedMain()
    let rig = rig(level: .standard)

    await rig.join.onSnapshot(snapshot)
    #expect(await waitUntil { transport.conversations.count == 3 })
    #expect(rig.progress.step == .minting)
    #expect(rig.marker.current == .filed, "not complete yet")

    await rig.join.onLists(naming)

    #expect(await waitUntil { rig.progress.step == .done })
    #expect(rig.marker.current == nil)
    #expect(rig.leaver.notices.isEmpty)
  }

  @Test("an erase from elsewhere ends a join that was making its DIDs, and nothing of it goes on")
  func eraseEndsTheJoin() async throws {
    try await givenChats(3)
    try await givenAPairedMain()
    let rig = rig(level: .standard)
    await rig.join.onSnapshot(snapshot)
    #expect(await waitUntil { transport.conversations.count == 3 })

    await rig.join.forget()
    await rig.join.onLists(naming)

    #expect(await !waitUntil(timeout: .seconds(2)) { rig.progress.step == .done })
    #expect(rig.progress.step == .idle)
  }

  @Test("a main device that stays quiet after the snapshot ends the join with an erase")
  func quietAfterSnapshot() async throws {
    try await givenChats(1)
    try await givenAPairedMain()
    let clock = TestClock()
    let rig = rig(level: .standard, sleeper: clock)

    await rig.join.onSnapshot(snapshot)

    #expect(
      await waitUntil(timeout: .seconds(30)) {
        clock.advance(by: .seconds(5))
        return !rig.leaver.notices.isEmpty
      })
    #expect(rig.leaver.notices == [.linkUnfinished])
  }

  @Test(
    "a snapshot that cannot be filed starts over from the code while nothing of it is here",
    arguments: [
      (BackupFailure.newerSchema, JoinStep.blocked(.outdated)),
      (.noSpace, .blocked(.noSpace)), (.corrupt, .failed),
    ])
  func failedImport(error: BackupFailure, step: JoinStep) async throws {
    try await givenAPairedMain()
    let rig = rig(level: .standard, restored: .failed(error))

    await rig.join.onSnapshot(snapshot)

    #expect(rig.progress.step == step)
    #expect(rig.marker.current == .paired)
    #expect(rig.leaver.notices.isEmpty)
  }

  @Test("an import that failed and left something behind erases the install")
  func failedImportThatLeftRows() async throws {
    try await givenAPairedMain()
    let rig = rig(level: .standard, restored: .failed(.noSpace), restorePending: true)

    await rig.join.onSnapshot(snapshot)

    #expect(await waitUntil { rig.leaver.notices == [.linkNoSpace] })
  }

  @Test(
    "a join that starts over after a failed one does not leave the next unlink swallowed",
    arguments: [false, true])
  func unlinkAfterAFailedJoin(timedOut: Bool) async throws {
    try await givenChats(1)
    try await givenAPairedMain()
    let clock = TestClock()
    let rig =
      timedOut
      ? rig(level: .standard, sleeper: clock)
      : rig(level: .standard, restored: .failed(.noSpace), restorePending: true)
    await rig.join.onSnapshot(snapshot)
    #expect(
      await waitUntil(timeout: .seconds(30)) {
        clock.advance(by: .seconds(5))
        return rig.leaver.notices.count == 1 && rig.progress.step == .idle
      })

    try rig.marker.mark(.filed)
    #expect(try await rig.join.resetBeforeDone())

    #expect(await waitUntil { rig.leaver.notices.count == 2 })
  }

  @Test("an unlink while the snapshot is filed undoes the join, and no DONE follows it")
  func unlinkMidImport() async throws {
    try await givenChats(2)
    try await givenAPairedMain()
    let gate = JoinGate()
    let rig = rig(level: .standard, gate: gate)
    let filing = Task { await rig.join.onSnapshot(snapshot) }
    #expect(await waitUntil { rig.progress.step == .importing })

    #expect(try await rig.join.resetBeforeDone())
    gate.open()
    await filing.value

    #expect(await waitUntil { rig.leaver.notices == [.linkUnfinished] })
    #expect(rig.progress.step != .done)
    #expect(transport.conversations.isEmpty)
  }

  @Test("an unlink after the join is done is no reset")
  func unlinkAfterDone() async throws {
    let rig = rig(level: .standard, stage: nil)
    rig.progress.set(.done)

    #expect(try await rig.join.resetBeforeDone() == false)
  }

  @Test("giving up the code lets its link DID go, and so does a refusal")
  func codeLetsItsDidGo() async throws {
    try await db.deviceStore.putOwnDevice(
      OwnDeviceRecord(
        id: Self.nonce, name: "", platform: "", main: true, linkOurDid: "did:peer:ours",
        linkPeerDid: ""))
    let rig = rig(level: .standard, stage: .code)
    rig.progress.set(.showingCode)

    await rig.join.cancel()

    #expect(transport.retired == ["did:peer:ours"])
    #expect(try await db.deviceStore.ownDevices().isEmpty)
    #expect(rig.marker.current == nil)

    try await db.deviceStore.putOwnDevice(
      OwnDeviceRecord(
        id: Self.nonce, name: "", platform: "", main: true, linkOurDid: "did:peer:second",
        linkPeerDid: ""))
    rig.progress.set(.showingCode)

    await rig.join.onRefused(
      ourDid: "did:peer:second", LinkRefusedBody(nonce: Self.nonce, reason: "limit"))

    #expect(transport.retired == ["did:peer:ours", "did:peer:second"])
  }
}

private final class JoinTransport: DeviceLinkTransport {
  private let state = OSAllocatedUnfairLock(initialState: (made: [String](), retired: [String]()))

  var conversations: [String] { state.withLock { $0.made } }
  var retired: [String] { state.withLock { $0.retired } }

  func mintLinkDid() async -> String? { nil }
  func advertiseLink(_ did: String) async -> Bool { true }
  func mintLinkBundle(ourDid: String) async -> PeerBundle? { nil }
  func deviceDidsKept(_ dids: [String]) {}
  func discardDeviceDid(_ did: String) async {}
  func mintDeviceDid(conversation: String) async -> String? {
    state.withLock {
      $0.made.append(conversation)
      return "did:mb:device-\($0.made.count)"
    }
  }
  func mintBundle(ourDid: String) async -> PeerBundle? { testInviterBundle }
  func startSession(ourDid: String, peerDid: String, keys: InviteKeys) async -> Bool { true }
  func send(envelope: String, ourDid: String, peerDid: String) async -> WireResult { .acked }
  func retire(ourDid: String, peerDid: String) async {
    state.withLock { $0.retired.append(ourDid) }
  }
}

/// Holds an import until a test lets it go.
private final class JoinGate: Sendable {
  private let pair = AsyncStream<Void>.makeStream()

  func open() { pair.continuation.yield() }

  func wait() async { for await _ in pair.stream { return } }
}

private struct JoinArchive: LinkArchive {
  let gate: JoinGate?
  let restored: BackupResult<BackupSummary>

  func createLink(key: [UInt8]) async -> BackupResult<Data> { .failed(.io(cause: nil)) }
  func restoreLink(_ archive: Data, key: [UInt8]) async -> BackupResult<BackupSummary> {
    await gate?.wait()
    return restored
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
