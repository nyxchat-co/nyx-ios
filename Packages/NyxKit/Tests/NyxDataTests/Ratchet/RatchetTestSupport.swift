import Foundation
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxNetwork
import NyxProtocol
import os

@testable import NyxData
@testable import NyxPersistence

/// What `RatchetService` asks of the rest of the app, answered from sets a test fills.
final class FakeRatchetDirectory: RatchetPeerDirectory {
  private struct State: Sendable {
    var known: Set<RatchetPair> = []
    var groupDids: Set<String> = []
    var peers: [RatchetPairAge] = []
    var haveUntil: Int64?
    var restored: [RatchetPair] = []
    var failingRestore = false
    var used: Set<String> = []
    var returns: [Int64] = []
    var admins: Set<RatchetPair> = []
    /// What a received frame told the directory, in order.
    var told: [String] = []
  }
  struct RestoreFailed: Error {}

  private let state = OSAllocatedUnfairLock(initialState: State())

  func know(_ ourDid: String, _ peerDid: String) {
    state.withLock { _ = $0.known.insert(RatchetPair(ourDid: ourDid, peerDid: peerDid)) }
  }

  func addGroupDid(_ did: String) {
    state.withLock { _ = $0.groupDids.insert(did) }
  }

  func setPeers(_ peers: [RatchetPair], since: Int64 = 0) {
    state.withLock { $0.peers = peers.map { RatchetPairAge(pair: $0, since: since) } }
  }

  func setHaveUntil(_ millis: Int64?) {
    state.withLock { $0.haveUntil = millis }
  }

  func isKnownPeer(ourDid: String, peerDid: String) async throws -> Bool {
    state.withLock { $0.known.contains(RatchetPair(ourDid: ourDid, peerDid: peerDid)) }
  }

  func isOurGroupDid(_ did: String) async throws -> Bool {
    state.withLock { $0.groupDids.contains(did) }
  }

  /// Makes `usesDid` say `did` belongs to a conversation of ours.
  func use(_ did: String) { state.withLock { _ = $0.used.insert(did) } }

  func usesDid(_ did: String) async throws -> Bool { state.withLock { $0.used.contains(did) } }

  func allPeers() async throws -> [RatchetPairAge] { state.withLock { $0.peers } }

  func haveUntil() async throws -> Int64? { state.withLock { $0.haveUntil } }

  func movedFrom(ourDid: String, formerDid: String) async throws -> MovedPeer? { nil }

  func isTaken(_ did: String, besides conversationId: String) async throws -> Bool { false }

  func moveBack(_ moved: MovedPeer, to formerDid: String) async throws {}

  func movedAfterInit(formerDid: String, at: Int64) async throws {}

  /// The last frame before each long silence the directory was told of.
  var returns: [Int64] { state.withLock { $0.returns } }

  func peerIsBack(ourDid: String, peerDid: String, previousAt: Int64) async throws {
    state.withLock {
      $0.returns.append(previousAt)
      $0.told.append("back")
    }
  }

  /// Makes `recordsAsAdmin` say our `ourDid` records `peerDid` as its group's admin.
  func admin(_ ourDid: String, _ peerDid: String) {
    state.withLock { _ = $0.admins.insert(RatchetPair(ourDid: ourDid, peerDid: peerDid)) }
  }

  func recordsAsAdmin(ourDid: String, peerDid: String) async throws -> Bool {
    state.withLock { $0.admins.contains(RatchetPair(ourDid: ourDid, peerDid: peerDid)) }
  }

  /// What a received frame told the directory, in order: `adm` with its pair, and `back`.
  var told: [String] { state.withLock { $0.told } }

  func namesUsAdmin(ourDid: String, peerDid: String) async throws {
    state.withLock { $0.told.append("adm \(ourDid) \(peerDid)") }
  }

  /// The pairs that were told a peer restored its device.
  var restored: [RatchetPair] { state.withLock { $0.restored } }

  /// From now on, `peerRestoredDevice` throws, as a closed database does.
  func failRestoredNotice() { state.withLock { $0.failingRestore = true } }

  func peerRestoredDevice(ourDid: String, peerDid: String, at: Int64) async throws {
    if state.withLock({ $0.failingRestore }) { throw RestoreFailed() }
    state.withLock { $0.restored.append(RatchetPair(ourDid: ourDid, peerDid: peerDid)) }
  }
}

/// `RestoredHistory` held in memory, with the failures a Keychain can have.
final class FixedRestoredHistory: RestoredHistory {
  struct Unreadable: Error {}

  private struct State: Sendable {
    var value: Int64?
    var unreadable = false
  }

  private let state: OSAllocatedUnfairLock<State>

  init(_ value: Int64?) {
    state = OSAllocatedUnfairLock(initialState: State(value: value))
  }

  /// Makes `get` throw, as a locked Keychain does.
  func makeUnreadable() { state.withLock { $0.unreadable = true } }

  func get() throws -> Int64? {
    try state.withLock { state in
      if state.unreadable { throw Unreadable() }
      return state.value
    }
  }

  func set(_ newestMs: Int64) throws { state.withLock { $0.value = newestMs } }

  func clear() throws { state.withLock { $0.value = nil } }
}

/// `RatchetInitSending` that records the asks.
final class RecordingInitSender: RatchetInitSending {
  struct Ask: Sendable, Hashable {
    let ourDid: String
    let peerDid: String
    let reason: InitReason
    let haveUntil: Int64?
  }

  private let asks = OSAllocatedUnfairLock<[Ask]>(initialState: [])

  var all: [Ask] { asks.withLock { $0 } }

  func send(ourDid: String, peerDid: String, reason: InitReason, haveUntil: Int64?) async {
    asks.withLock {
      $0.append(Ask(ourDid: ourDid, peerDid: peerDid, reason: reason, haveUntil: haveUntil))
    }
  }
}

/// A `RatchetCryptoProvider` over one fixed pickle key, with the real engine.
struct FixedKeyCryptoProvider: RatchetCryptoProvider {
  private let crypto: NaviaRatchetCrypto

  init(seed: UInt8) throws {
    crypto = try NaviaRatchetCrypto(pickleKey: Data(repeating: seed, count: 32))
  }

  func get() throws -> any RatchetCrypto { crypto }

  func release() {}
}

/// Navia's check of a signed device list, answered from what a test sets: the list a blob stands
/// for, or a refusal for a blob it was told nothing of.
final class FakeDeviceVerifier: Sendable {
  struct Refused: Error {}

  private let lists = OSAllocatedUnfairLock<[Data: VerifiedDevices]>(initialState: [:])

  /// A blob that names `root` first, as a real list does, made unique by `version`.
  static func blob(root: String, version: UInt32) -> Data {
    var bytes = Array("NYXD".utf8) + [0x01]
    bytes += withUnsafeBytes(of: version.bigEndian, Array.init)
    let did = Array(root.utf8)
    bytes += [UInt8(did.count >> 8), UInt8(did.count & 0xFF)] + did
    return Data(bytes)
  }

  func accepts(_ blob: Data, as list: VerifiedDevices) {
    lists.withLock { $0[blob] = list }
  }

  func verify(_ blob: Data, root: String) async throws -> VerifiedDevices {
    guard let list = lists.withLock({ $0[blob] }), list.rootDid == root else { throw Refused() }
    return list
  }
}

/// One device of a pair: its database, its journal and a `RatchetService` over the real vodozemac
/// engine. A restart is `restarted()`: new objects over the same database.
final class RatchetPeer: Sendable {
  static let chatType = "https://didcomm.org/chat/1.0/message"

  let did: String
  let storage: TestDatabase
  let directory = FakeRatchetDirectory()
  let initSender = RecordingInitSender()
  let clock: ManualClock
  let provider: FixedKeyCryptoProvider
  let journal: InboxJournalRecorder
  let service: RatchetService
  let intake: DeviceListIntake?

  /// With `verifier`, the device is one of an account with device lists: its service takes them in.
  init(
    did: String, clock: ManualClock, storage: TestDatabase? = nil, seed: UInt8 = 7,
    verifier: FakeDeviceVerifier? = nil,
    holdSleep: @escaping @Sendable (Duration) async -> Void = { _ in }
  ) throws {
    self.did = did
    self.clock = clock
    let storage = try storage ?? TestDatabase()
    self.storage = storage
    provider = try FixedKeyCryptoProvider(seed: seed)
    journal = InboxJournalRecorder(
      store: storage.inboxJournal, maxAttempts: AppConstants.WebSocket.inboxMaxHandlerAttempts)
    let directory = directory
    let initSender = initSender
    let intake = verifier.map { verifier in
      DeviceListIntake(
        store: storage.deviceStore, ratchet: storage.ratchet, peers: directory,
        verify: { try await verifier.verify($0, root: $1) }, clock: clock)
    }
    self.intake = intake
    service = RatchetService(
      store: storage.ratchet, journal: journal,
      transaction: GRDBTransactionRunner(database: storage.database), cryptoProvider: provider,
      directory: directory, deviceStore: verifier == nil ? nil : storage.deviceStore,
      deviceIntake: intake, initSender: { initSender }, clock: clock, holdSleep: holdSleep)
  }

  /// The same device after a process death: new objects over the same database.
  func restarted() throws -> RatchetPeer {
    try RatchetPeer(did: did, clock: clock, storage: storage)
  }

  /// A frame of `inner` under the session with `peer`, sealed as the choke point seals it.
  func seal(_ id: String, to peer: RatchetPeer, body: String = "{}") async throws -> Data {
    try await service.encrypt(
      ourDid: did, peerDid: peer.did,
      plaintext: RatchetWire.innerBytes(
        id: id, type: Self.chatType, body: body, createdTime: clock.currentTimeMillis))
  }

  /// `ct`, from `sender`, arriving at this device. The journal row is built from the inner
  /// message as the socket manager builds it: its message id is the inner id, its payload the
  /// document.
  func receive(
    _ ct: Data, from sender: RatchetPeer, digest: String? = nil, createdTimeSeconds: Int64? = nil,
    devices: Data? = nil,
    document: @escaping @Sendable (RatchetWire.Inner) -> String = { "doc:" + $0.id }
  ) async throws -> RatchetReceiveOutcome {
    let digest = digest ?? "digest-" + ct.base64EncodedString()
    let frame = RatchetFrame(
      ourDid: did, peerDid: sender.did, to: [did], ct: ct, frameDigest: digest,
      createdTimeSeconds: createdTimeSeconds ?? clock.currentTimeMillis / 1_000, devices: devices)
    let candidate = InboxRow(
      frameDigest: digest, senderDid: sender.did, messageId: "outer-" + digest, payload: "{}",
      state: .pending, receivedAt: clock.currentTimeMillis)
    return try await service.receive(frame, candidate: candidate, document: document)
  }

  /// The ids of the PENDING rows of the journal, oldest first.
  func pendingIds() async throws -> [String] {
    try await journal.pending().map(\.messageId)
  }
}

extension RatchetReceiveOutcome {
  /// The journal row an admitted frame left, nil for a drop.
  var row: InboxRow? {
    if case .admitted(let admission) = self { return admission.row }
    return nil
  }

  var dropReason: RatchetDropReason? {
    if case .dropped(let reason) = self { return reason }
    return nil
  }
}
