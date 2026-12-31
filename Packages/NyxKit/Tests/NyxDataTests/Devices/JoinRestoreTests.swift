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
  private let progress = JoinProgress()
  private let outbox: SyncOutbox

  init() throws {
    db = try TestDatabase()
    outbox = SyncOutbox(
      store: SyncStore(database: db.database), devices: db.deviceStore,
      conversations: db.conversations, contacts: db.contacts, wire: ScriptedControlWire(),
      draw: { $0.lowerBound },
      clock: ManualClock(wallMillis: 10_000))
  }

  private func join(level: PrivacyLevel, archive: any LinkArchive) -> JoinAccountUseCase {
    JoinAccountUseCase(
      env: JoinEnvironment(chosen: level), transport: transport, store: db.deviceStore,
      archive: archive,
      minter: DeviceMinter(
        roots: OwnRoots(conversations: db.conversations, groupMembers: db.groupMembers),
        transport: transport, store: db.deviceStore, outbox: outbox, directory: db.devices,
        anonymity: FixedAnonymity(isOn: level == .maximum)),
      signer: NoSigner(), ratchet: { fatalError("no session here") }, progress: progress,
      rootMover: NoRootMover())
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

  @Test("at Maximum the join makes no mailbox")
  func maximumMintsNone() async throws {
    try await givenChats(3)
    try await givenAPairedMain()
    let use = join(level: .maximum, archive: JoinArchive(gate: nil))

    await use.onSnapshot(snapshot)

    #expect(progress.step == .done)
    #expect(transport.conversations.isEmpty)
  }

  @Test("below Maximum the join makes a DID for every chat")
  func standardMintsAll() async throws {
    try await givenChats(3)
    try await givenAPairedMain()
    let use = join(level: .standard, archive: JoinArchive(gate: nil))

    await use.onSnapshot(snapshot)

    #expect(progress.step == .done)
    #expect(transport.conversations.count == 3)
  }

  @Test("an unlink while the snapshot is filed ends the join as failed, and no DONE follows it")
  func unlinkMidImport() async throws {
    try await givenChats(2)
    try await givenAPairedMain()
    let gate = JoinGate()
    let use = join(level: .standard, archive: JoinArchive(gate: gate))
    let filing = Task { await use.onSnapshot(snapshot) }
    #expect(await waitUntil { progress.step == .importing })

    #expect(await use.resetOnUnlink())
    gate.open()
    await filing.value

    #expect(progress.step == .failed)
    #expect(transport.conversations.isEmpty)
  }

  @Test("an unlink after the join is done is no reset")
  func unlinkAfterDone() async throws {
    progress.set(.done)

    #expect(await join(level: .standard, archive: JoinArchive(gate: nil)).resetOnUnlink() == false)
  }

  @Test("giving up the code lets its link DID go, and so does a refusal")
  func codeLetsItsDidGo() async throws {
    try await db.deviceStore.putOwnDevice(
      OwnDeviceRecord(
        id: Self.nonce, name: "", platform: "", main: true, linkOurDid: "did:peer:ours",
        linkPeerDid: ""))
    let use = join(level: .standard, archive: JoinArchive(gate: nil))
    progress.set(.showingCode)

    await use.cancel()

    #expect(transport.retired == ["did:peer:ours"])
    #expect(try await db.deviceStore.ownDevices().isEmpty)

    try await db.deviceStore.putOwnDevice(
      OwnDeviceRecord(
        id: Self.nonce, name: "", platform: "", main: true, linkOurDid: "did:peer:second",
        linkPeerDid: ""))
    progress.set(.showingCode)

    await use.onRefused(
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

private struct JoinEnvironment: LinkEnvironment {
  let chosen: PrivacyLevel
  func level() async -> PrivacyLevel { chosen }
  func subscribed() async -> Bool { true }
  func deviceName() -> String { "Tablet" }
  func platform() -> String { "ios" }
}

private struct NoSigner: ListSigner {
  func sign(root: String, version: UInt32, devices: [(did: String, ik: Data)]) async throws
    -> SignedList
  { SignedList(blob: Data(), tag: "t") }
  func tag(of blob: Data) async throws -> String { "t" }
}

/// Holds an import until a test lets it go.
private final class JoinGate: Sendable {
  private let pair = AsyncStream<Void>.makeStream()

  func open() { pair.continuation.yield() }

  func wait() async { for await _ in pair.stream { return } }
}

private struct JoinArchive: LinkArchive {
  let gate: JoinGate?

  func createLink(key: [UInt8]) async -> BackupResult<Data> { .failed(.io(cause: nil)) }
  func restoreLink(_ archive: Data, key: [UInt8]) async -> BackupResult<BackupSummary> {
    await gate?.wait()
    return .success(BackupSummary(records: 1, rows: 1, mediaFiles: 0, bytes: 1))
  }
  func createHistory(output: any ArchiveByteSink, key: SecretBytes) async -> BackupResult<
    BackupSummary
  > { .failed(.io(cause: nil)) }
  func restoreHistory(input: any ArchiveByteSource, key: SecretBytes) async -> BackupResult<
    BackupSummary
  > { .failed(.io(cause: nil)) }
}
