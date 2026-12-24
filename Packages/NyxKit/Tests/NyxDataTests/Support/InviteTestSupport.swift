import CryptoKit
import Foundation
@preconcurrency import Navia
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxNetwork
import NyxProtocol
import NyxSecurity
import NyxTestSupport
import Testing
import os

@testable import NyxData
@testable import NyxPersistence

/// The values the invite repository's tests share: nyx-android's `InviteRepositoryImplTest`'s.
enum InviteFixture {
  /// The mediator origin the repository mints its pairwise DIDs with, unless a test gives another.
  static let mediatorOrigin = "https://mediator.example.org"
  static let myDid = "did:peer:2.Ez6LSbysY2xFMRpGMhb7tFTLMpeuPRaqaWM8ecxnYuo1Ubg2M"
  static let contactDid = "did:peer:2.Ez6LSpSrLxbAhg2SHwKk7kwpsH7DM7QjMcnCPjvbaLPmPTQZ2"
  static let nonce = "9f86d081884c7d659a2feaa0c55ad015"
  static let secondNonce = "4e07408562bedb8b60ce05c1decfe3ad"
  static let secondPairwiseDid = "did:peer:2.Ez6LSsecondPairwiseDid00000000000000000000000000000"
  static let secondScannerDid = "did:peer:2.Ez6LSsecondScannerDid000000000000000000000000000000"
  static let firstScanDid = "did:peer:2.EzFirstScanPairwiseDid"
  static let serverDid = "did:peer:2.EzServerDid"

  /// The category of the pending-connection records and their index.
  static let category = "pending_connections"

  /// The key of the pending index inside `category`.
  static let indexKey = "__pending_index"

  /// The time every test runs at: `MessageHarness`'s wall clock.
  static let now: Int64 = 1_700_000_000_000

  static let pendingTtlMs = AppConstants.Invite.pendingRequestTTL.wholeMilliseconds
  static let unconfirmedAcceptTtlMs = AppConstants.Invite.unconfirmedAcceptTTL.wholeMilliseconds
  static let sendWaitForAuthMs = AppConstants.WebSocket.sendWaitForAuth.wholeMilliseconds
  static let networkActionGraceMs = AppConstants.WebSocket.networkActionGrace.wholeMilliseconds
  static let sendConfirmTimeoutMs = AppConstants.WebSocket.sendConfirmTimeout.wholeMilliseconds

  /// A stored pending-connection record, as the repository writes it, with the accept fields only
  /// when they are given.
  static func storedRecord(
    pairwiseDid: String = myDid,
    createdAt: Int64 = now,
    nonce recordNonce: String = nonce,
    contactName: String = "Bojana",
    acceptedSenderDid: String? = nil,
    acceptedSenderName: String? = nil,
    acceptedAt: Int64? = nil,
    exported: Bool = false
  ) -> String {
    var json = JSONObject()
    json.put("my_pairwise_did", pairwiseDid)
    json.put("my_server_did", serverDid)
    json.put("nonce", recordNonce)
    json.put("contact_name", contactName)
    json.put("timestamp", createdAt)
    if let acceptedSenderDid { json.put("accepted_sender_did", acceptedSenderDid) }
    if let acceptedSenderName { json.put("accepted_sender_name", acceptedSenderName) }
    if let acceptedAt { json.put("accepted_at", acceptedAt) }
    if exported { json.put("exported", true) }
    return json.serialized() ?? ""
  }

  /// A stored record whose accept of `contactDid` was recorded at `acceptedAt`.
  static func recordWithAccept(
    createdAt: Int64 = now, acceptedAt: Int64 = now, recordNonce: String = nonce
  ) -> String {
    storedRecord(
      createdAt: createdAt, nonce: recordNonce, acceptedSenderDid: contactDid,
      acceptedSenderName: "Bojana", acceptedAt: acceptedAt)
  }

  /// The pending index as the repository stores it, with `entries` as nonce to index timestamp.
  static func indexPayload(_ entries: [(nonce: String, timestamp: Int64)]) -> String {
    var array = JSONArray()
    for entry in entries {
      var item = JSONObject()
      item.put("nonce", entry.nonce)
      item.put("timestamp", entry.timestamp)
      array.put(.object(item))
    }
    var payload = JSONObject()
    payload.put("entries", array)
    return payload.serialized() ?? ""
  }

  /// The INVITE the scanner accepts: `nonce` from `contactDid`, addressed to `myDid`.
  static func acceptRequest() -> AcceptInvitationRequest {
    AcceptInvitationRequest(
      inviteId: nonce, senderDid: contactDid, senderName: "Bojana", receiverDid: myDid)
  }

  /// The profile the accept announces.
  static let user = User(displayName: "Sara", avatar: nil, biometricsEnabled: false)

  /// What Navia's store throws for a key it does not hold; the repository reads it as nil.
  static func notFound() -> DidCommError {
    .DatabaseError(message: "Database error: Item not found")
  }

  /// What `NaviaRepositoryImpl` answers a cancelled caller of a secure-data call: the operation's
  /// error, with Kotlin's `null` for the message a `CancellationError` lacks, caused by the
  /// cancellation.
  static func cancelledDataCall(_ failure: String) -> AppError {
    .databaseError(message: "\(failure): null", cause: CancellationError())
  }

  /// What `NaviaRepositoryImpl` answers a cancelled caller of `generateDID` or `packRouted`, as
  /// `cancelledDataCall` does.
  static func cancelledCall(_ failure: String) -> AppError {
    .generalError(message: "\(failure): null", cause: CancellationError())
  }
}

/// The `pending_connections` category of Navia's secure store as both of the repository's Navia
/// modes reach it: Android's `AcceptWorld.store`. It keeps what the repository writes and forgets
/// a record once it is burned.
final class PendingStore: Sendable {
  private struct State: Sendable {
    var records: [String: String] = [:]
    var naviaOpen = true
    var failNextReadOf: String?
    var beforeNextIndexUpdate: (@Sendable () async -> Void)?
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  /// The record under `key`, nil for none.
  subscript(key: String) -> String? {
    get { state.withLock { $0.records[key] } }
    set { state.withLock { $0.records[key] = newValue } }
  }

  func contains(_ key: String) -> Bool { self[key] != nil }

  /// The keys of the pending-connection records, the index's left out.
  var recordKeys: [String] {
    state.withLock { $0.records.keys.filter { !KotlinText.equals($0, InviteFixture.indexKey) } }
  }

  func removeAll() { state.withLock { $0.records.removeAll() } }

  /// Whether Navia is open. While it is not, every `IfOpen` operation throws `NaviaClosedError`,
  /// as after the app lock; `NaviaRepository`'s operations would open it.
  var naviaOpen: Bool {
    get { state.withLock { $0.naviaOpen } }
    set { state.withLock { $0.naviaOpen = newValue } }
  }

  /// The key whose next read fails, once, as a busy secure store does.
  var failNextReadOf: String? {
    get { state.withLock { $0.failNextReadOf } }
    set { state.withLock { $0.failNextReadOf = newValue } }
  }

  /// Runs `hook` once, inside the next update of the index, before it is written.
  func beforeNextIndexUpdate(_ hook: @escaping @Sendable () async -> Void) {
    state.withLock { $0.beforeNextIndexUpdate = hook }
  }

  /// Whether the read of `key` is the one armed to fail, disarming it.
  func takeFailedRead(of key: String) -> Bool {
    state.withLock { state in
      guard let armed = state.failNextReadOf, KotlinText.equals(armed, key) else { return false }
      state.failNextReadOf = nil
      return true
    }
  }

  /// Runs the hook armed for the next index update when `key` is the index.
  func runIndexHook(for key: String) async {
    guard KotlinText.equals(key, InviteFixture.indexKey) else { return }
    let hook = state.withLock { state in
      defer { state.beforeNextIndexUpdate = nil }
      return state.beforeNextIndexUpdate
    }
    await hook?()
  }

  /// Writes the pending index as the repository stores it.
  func index(_ entries: (nonce: String, timestamp: Int64)...) {
    self[InviteFixture.indexKey] = InviteFixture.indexPayload(entries)
  }

  /// The nonces in the stored pending index, in order.
  var indexedNonces: [String] {
    guard let raw = self[InviteFixture.indexKey], let index = try? JSONObject(parsing: raw),
      let array = index.optJSONArray("entries")
    else { return [] }
    return (0..<array.count).compactMap { array.optJSONObject($0)?.optString("nonce") }
  }

  /// The record under `InviteFixture.nonce`, parsed; nil once it is burned.
  func recorded() -> JSONObject? {
    self[InviteFixture.nonce].flatMap { try? JSONObject(parsing: $0) }
  }
}

/// `NaviaManager`'s `IfOpen` operations over a `PendingStore`, as nyx-android's tests stub them
/// on the mocked `NaviaManager`: each one throws `NaviaClosedError` while the store says Navia is
/// closed, and a key the store does not hold reads as Navia's own `not found` error.
final class FakeInviteNavia: InviteNavia {
  enum Call: Hashable, Sendable {
    case getIfOpen(category: String, key: String)
    case insertIfOpen(category: String, key: String, value: String)
    case updateIfOpen(category: String, key: String, value: String)
    case removeIfOpen(category: String, key: String)
    case packRoutedIfOpen(String, from: String, to: String)
  }

  typealias Pack =
    @Sendable (_ message: String, _ from: String, _ to: String) async throws ->
    String

  private let store: PendingStore
  private let state = OSAllocatedUnfairLock(initialState: (calls: [Call](), pack: Pack?.none))

  init(store: PendingStore) {
    self.store = store
  }

  /// Every call so far, in order.
  var calls: [Call] { state.withLock { $0.calls } }

  /// What `packRoutedIfOpen` does from now on, once Navia is open; nil packs to `packed-jwe`.
  func answerPack(_ pack: Pack?) {
    state.withLock { $0.pack = pack }
  }

  private func record(_ call: Call) throws {
    state.withLock { $0.calls.append(call) }
    if !store.naviaOpen { throw NaviaClosedError() }
  }

  func getIfOpen(category: String, key: String) async throws -> String {
    try record(.getIfOpen(category: category, key: key))
    if store.takeFailedRead(of: key) {
      throw DidCommError.DatabaseError(message: "Database error: store busy")
    }
    guard let value = store[key] else { throw InviteFixture.notFound() }
    return value
  }

  func insertIfOpen(category: String, key: String, value: String) async throws {
    try record(.insertIfOpen(category: category, key: key, value: value))
    store[key] = value
  }

  func updateIfOpen(category: String, key: String, value: String) async throws {
    try record(.updateIfOpen(category: category, key: key, value: value))
    await store.runIndexHook(for: key)
    store[key] = value
  }

  func removeIfOpen(category: String, key: String) async throws {
    try record(.removeIfOpen(category: category, key: key))
    store[key] = nil
  }

  func packRoutedIfOpen(_ message: String, from: String, to: String) async throws -> RoutedFrame {
    try record(.packRoutedIfOpen(message, from: from, to: to))
    let frame: String
    if let pack = state.withLock({ $0.pack }) {
      frame = try await pack(message, from, to)
    } else {
      frame = "packed-jwe"
    }
    return RoutedFrame(frame: frame, ackId: Self.ackID(of: frame))
  }

  /// The forward id a packed `frame` carries: the mediator's ACK of it names this.
  static func ackID(of frame: String) -> String { "ack-of:\(frame)" }
}

/// A value a fake captures inside a call, for the test to read afterwards.
final class Captured<Value: Sendable>: Sendable {
  private let stored = OSAllocatedUnfairLock<Value?>(initialState: nil)

  init() {}

  var value: Value? { stored.withLock { $0 } }

  func set(_ value: Value) {
    stored.withLock { $0 = value }
  }
}

/// The conversations a resume reported as committed, in order.
final class CommittedConversations: Sendable {
  private let ids = OSAllocatedUnfairLock<[String]>(initialState: [])

  var all: [String] { ids.withLock { $0 } }

  func append(_ id: String) {
    ids.withLock { $0.append(id) }
  }
}

/// The mediator's invite-key directory, answering as scripted: it lists `prekey/1`, stores every
/// key and hands over the bundle of `FakeNaviaRepository.testBundle` until a test sets another
/// answer. It records each key stored and each DID asked for.
/// An `InviteSlotDirectory` that holds what is put, answers a put or a drop as a test sets, and
/// records the slots dropped.
final class FakeInviteSlotDirectory: InviteSlotDirectory, Sendable {
  private struct State {
    var putAnswer = SlotResult<Void>.ok(())
    var slots: [String: String] = [:]
    var openSlots: [String: String] = [:]
    var dropped: [String] = []
    var dropAnswer = SlotResult<Void>.ok(())
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  var slots: [String: String] { state.withLock { $0.slots } }
  var dropped: [String] { state.withLock { $0.dropped } }
  /// The blobs put as open slots, by id.
  var openSlots: [String: String] { state.withLock { $0.openSlots } }
  func answerPut(_ answer: SlotResult<Void>) { state.withLock { $0.putAnswer = answer } }
  func answerDrop(_ answer: SlotResult<Void>) { state.withLock { $0.dropAnswer = answer } }

  func listed() -> Bool { true }

  func put(did: String, id: String, blob: String, open: Bool, ttl: Duration) async throws
    -> SlotResult<Void>
  {
    state.withLock { state in
      if case .ok = state.putAnswer {
        if open { state.openSlots[id] = blob } else { state.slots[id] = blob }
      }
      return state.putAnswer
    }
  }

  func get(id: String, via: String) async throws -> SlotResult<String> {
    state.withLock { state in state.openSlots[id].map { .ok($0) } ?? .gone }
  }

  func take(id: String, claim: Data, via: String) async throws -> SlotResult<String> {
    state.withLock { state in state.slots[id].map { .ok($0) } ?? .gone }
  }

  func drop(did: String, id: String) async throws -> SlotResult<Void> {
    state.withLock { state in
      guard case .ok = state.dropAnswer else { return state.dropAnswer }
      state.slots[id] = nil
      state.openSlots[id] = nil
      state.dropped.append(id)
      return .ok(())
    }
  }
}

final class FakeInviteKeyDirectory: InviteKeyDirectory, Sendable {
  private struct State {
    var isListed = true
    var publishAnswer = KeyResult<Int>.ok(0)
    var fetchAnswer = KeyResult<Data>.ok(FakeNaviaRepository.testBundle.kem)
    var published: [Data] = []
    var publishedDids: [String] = []
    var fetched: [String] = []
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  func listed() -> Bool { state.withLock { $0.isListed } }

  func publish(did: String, kem: Data) async throws -> KeyResult<Void> {
    state.withLock { state in
      state.published.append(kem)
      state.publishedDids.append(did)
      return state.publishAnswer.map { _ in () }
    }
  }

  func fetch(did: String) async throws -> KeyResult<Data> {
    state.withLock { state in
      state.fetched.append(did)
      return state.fetchAnswer
    }
  }

  func answer(
    listed: Bool = true, publish: KeyResult<Int> = .ok(0),
    fetch: KeyResult<Data> = .ok(FakeNaviaRepository.testBundle.kem)
  ) {
    state.withLock { state in
      state.isListed = listed
      state.publishAnswer = publish
      state.fetchAnswer = fetch
    }
  }

  var published: [Data] { state.withLock { $0.published } }
  var publishedDids: [String] { state.withLock { $0.publishedDids } }
  var fetched: [String] { state.withLock { $0.fetched } }
}

/// The invite repository over the fakes nyx-android's `InviteRepositoryImplTest` mocks, with the
/// conversations and contacts in a real database.
///
/// - The pending-connection records live in `store`, which backs both `navia`'s secure-data calls
///   and `inviteNavia`'s `IfOpen` ones, as Android's `AcceptWorld` does. An empty store answers
///   nil for every key, as Android's `Result.Success(null)` stubs do.
/// - `messageRepository` and `contactRepository` record every call and pass it on to the real
///   repositories over `messages.db`, unless a test stubs them to fail.
/// - The socket is connected; its AUTH waits and its confirmed sends are ACKed, and it waits for
///   an authenticated socket on the send budget only, answering false for any other.
/// - The account is the real `AccountStore` of `db`, empty, so the first invite mints the server
///   DID.
final class InviteHarness: Sendable {
  let messages: MessageHarness
  let store: PendingStore
  let navia = FakeNaviaRepository()
  let inviteNavia: FakeInviteNavia
  let messageRepository = FakeMessageRepository()
  let contactRepository = FakeContactRepository()
  let contactVerification = FakeContactVerificationRepository()
  /// The activation that fails next, once, whichever write reaches it.
  private let nextStatusFailure = OSAllocatedUnfairLock<(@Sendable () throws -> Bool)?>(
    initialState: nil)
  let userRepository = FakeUserRepository()
  /// The invite-key directory: it lists `prekey/1`, stores and hands over the test bundle's key.
  let keyDirectory = FakeInviteKeyDirectory()
  /// The mediator's slots for word codes.
  let slotDirectory = FakeInviteSlotDirectory()
  /// The writer of the advertises; it answers success until a test sets another answer.
  let advertiser = FakeMediatorAdvertising()
  let logs = RecordingLogSink()
  let flowLogs = RecordingLogSink()

  var db: TestDatabase { messages.db }

  /// Drops the account table, so each read and write of the account fails.
  func breakAccountReads() async throws {
    try await db.database.write { try $0.execute(sql: "DROP TABLE account") }
  }

  /// Makes the account table refuse every new row, so the first write of the server DID fails.
  func refuseAccountWrites() async throws {
    try await db.database.write {
      try $0.execute(
        sql: """
          CREATE TRIGGER refuse_account BEFORE INSERT ON account \
          BEGIN SELECT RAISE(ABORT, 'refused'); END
          """)
    }
  }
  var socket: FakeWebSocketRepository { messages.socket }

  init() throws {
    messages = try MessageHarness(wallMillis: InviteFixture.now)
    let store = PendingStore()
    self.store = store
    inviteNavia = FakeInviteNavia(store: store)

    navia.stub { stubs in
      stubs.generateDID = { _, _ in .success(InviteFixture.myDid) }
      stubs.packRouted = { _, _, _ in
        .success(RoutedFrame(frame: "packed-jwe", ackId: "ack-of:packed-jwe"))
      }
      stubs.getSecureData = { _, key in
        if store.takeFailedRead(of: key) { return .error(.databaseError(message: "store busy")) }
        return .success(store[key])
      }
      stubs.storeSecureData = { _, key, value in
        store[key] = value
        return .success(())
      }
      stubs.updateSecureData = { _, key, value in
        await store.runIndexHook(for: key)
        store[key] = value
        return .success(())
      }
      stubs.removeSecureData = { _, key in
        store[key] = nil
        return .success(())
      }
    }
    socket.stub { stubs in
      stubs.sendRoutedAndConfirm = { _, _ in .acked }
      // Only the two budgets answer: an accept that waits any other budget fails every success
      // below, and a zero budget would fail an accept tapped during a reconnect.
      stubs.awaitConnected = { timeoutMs in
        timeoutMs == InviteFixture.networkActionGraceMs
          || timeoutMs == InviteFixture.sendWaitForAuthMs
      }
    }
    let real = messages.repository
    let nextStatusFailure = nextStatusFailure
    // A code that never left the screen goes ACTIVE through the verifying write, any other
    // through the plain one; both reach the same row, and both can be made to fail once
    let activate: @Sendable (String, ConversationStatus, ConversationStatus) async throws -> Bool =
      {
        conversationId, expectedStatus, newStatus in
        if let fail = nextStatusFailure.withLock({ failure in
          defer { failure = nil }
          return failure
        }) {
          return try fail()
        }
        return try await real.updateConversationStatusWithLock(
          conversationId: conversationId, expectedStatus: expectedStatus, newStatus: newStatus)
      }
    contactVerification.stub { stubs in
      stubs.activateShownInvite = { try await activate($0, .pending, .active) }
    }
    messageRepository.stub { stubs in
      stubs.createConversation = { try await real.createConversation($0) }
      stubs.updateConversationStatusWithLock = { try await activate($0, $1, $2) }
      stubs.getConversationById = { try await real.getConversationById($0) }
      stubs.findConversationByParticipantDid = {
        try await real.findConversationByParticipantDid($0)
      }
      stubs.findPendingDirectConversations = {
        try await real.findPendingDirectConversations(peerDid: $0)
      }
      stubs.getConversations = { real.getConversations() }
      stubs.deleteConversation = { try await real.deleteConversation($0) }
      stubs.removeEmptyPendingDirect = { try await real.removeEmptyPendingDirect($0) }
    }
    let contacts = ContactRepositoryImpl(
      contactStore: messages.db.contacts, conversationStore: messages.db.conversations)
    contactRepository.stub { stubs in
      stubs.upsertDirectContact = {
        try await contacts.upsertDirectContact(conversationId: $0, peerDid: $1, displayName: $2)
      }
    }
    userRepository.stub { $0.getCurrentUser = { InviteFixture.user } }
  }

  /// The repository, with `advertiser` answering the advertises unless another is given.
  func repository(
    advertiser: (any MediatorAdvertising)? = nil,
    mediatorOrigin: MediatorOriginConfig = MediatorOriginConfig(
      origin: InviteFixture.mediatorOrigin),
    mailboxes: MailboxFlows? = nil,
    mailboxCloser: (any MailboxClosing)? = nil,
    newContactRings: (any NewContactRings)? = nil,
    payFunding: (any PayFunding)? = nil,
    bringUpMainSocket: @escaping @Sendable () async -> Void = {}
  ) -> InviteRepositoryImpl {
    let db = db
    let writer: any MediatorAdvertising = advertiser ?? self.advertiser
    return InviteRepositoryImpl(
      webSocketRepository: socket, naviaRepository: navia, navia: inviteNavia,
      mediatorAuthAdvertiser: writer, accountStore: db.account,
      messageRepository: messageRepository, userRepository: userRepository,
      contactRepository: contactRepository, contactVerification: contactVerification,
      keyDirectory: keyDirectory, slotDirectory: slotDirectory,
      slotCodec: InviteSlotCodec(argon2: HashArgon2()),
      wordCode: WordCode(words: WordCodeTestWords.list),
      pendingInvitationStore: db.pendingInvitations,
      mediatorDID: MessageHarness.mediatorDid, mediatorOrigin: mediatorOrigin,
      clock: messages.wallClock,
      newID: WireLimits.newID, randomBytes: { try SecureRandom.bytes(count: $0) },
      log: logs.log(.contacts), flowLog: flowLogs.log(.contacts), mailboxes: mailboxes,
      mailboxCloser: mailboxCloser, newContactRings: newContactRings, payFunding: payFunding,
      bringUpMainSocket: bringUpMainSocket)
  }

  /// Fails the next conversation status update, once, as `fail` does: false, or a throw.
  func failNextStatusUpdate(_ fail: @escaping @Sendable () throws -> Bool) {
    nextStatusFailure.withLock { $0 = fail }
  }

  /// A DIRECT conversation with `InviteFixture.contactDid`, ours on `InviteFixture.myDid`.
  func insertDirectConversation(_ id: String, _ status: ConversationStatus) async throws {
    try await db.insert(
      conversationRecord(
        id: id, status: status,
        participants: [
          participant(InviteFixture.contactDid, "Bojana", isCurrentUser: false),
          participant(InviteFixture.myDid, "Sara", isCurrentUser: true),
        ]))
  }

  /// Every DIRECT conversation stored.
  func conversations() async throws -> [Conversation] {
    try await db.conversations.getConversationsByType(ConversationType.direct.rawValue)
      .map { ConversationMapper.toDomainModel($0) }
  }

  func conversation(_ id: String) async throws -> Conversation? {
    try await db.conversations.getConversationById(id).map { ConversationMapper.toDomainModel($0) }
  }

  // MARK: - Calls

  /// The packed messages handed to a confirmed send, in order.
  var confirmedSends: [String] {
    socket.calls.compactMap { call in
      if case .sendRoutedAndConfirm(let frame, _) = call { return frame.frame }
      return nil
    }
  }

  /// The frames written one at a time, in order.
  var sentMessages: [String] { messages.sentMessages }

  /// The plaintexts `NaviaRepository` packed, with their sender and recipient, in order.
  var naviaPacks: [(plaintext: String, sender: String, recipient: String)] {
    navia.calls.compactMap { call in
      if case .packRouted(let plaintext, let sender, let recipient) = call {
        return (plaintext, sender, recipient)
      }
      return nil
    }
  }

  /// The DIDs `NaviaRepository` was asked to generate, in order.
  var didGenerations: [FakeNaviaRepository.Call] {
    navia.calls.filter { call in
      if case .generateDID = call { return true }
      return false
    }
  }

  /// The plaintexts packed on an open Navia, with their sender and recipient, in order.
  var openNaviaPacks: [(plaintext: String, from: String, to: String)] {
    inviteNavia.calls.compactMap { call in
      if case .packRoutedIfOpen(let plaintext, let from, let to) = call {
        return (plaintext, from, to)
      }
      return nil
    }
  }

  /// The conversations handed to `createConversation`, in order.
  var createdConversations: [Conversation] {
    messageRepository.calls.compactMap { call in
      if case .createConversation(let conversation) = call { return conversation }
      return nil
    }
  }

  /// How many conversation status updates were asked for, by either write.
  var statusUpdates: Int {
    messageRepository.calls.count { call in
      if case .updateConversationStatusWithLock = call { return true }
      return false
    }
      + contactVerification.calls.count { call in
        if case .activateShownInvite = call { return true }
        return false
      }
  }

  /// How many conversation status updates the plain write was asked for.
  var plainStatusUpdates: Int {
    messageRepository.calls.count { call in
      if case .updateConversationStatusWithLock = call { return true }
      return false
    }
  }

  /// How many contacts were stored.
  var contactUpserts: [FakeContactRepository.Call] {
    contactRepository.calls.filter { call in
      if case .upsertDirectContact = call { return true }
      return false
    }
  }

  /// Whether `NaviaRepository` was asked to update any record.
  var naviaUpdated: Bool {
    navia.calls.contains { call in
      if case .updateSecureData = call { return true }
      return false
    }
  }

  /// Whether `NaviaRepository` burned the record of `nonce`.
  func naviaRemoved(_ nonce: String = InviteFixture.nonce) -> Bool {
    navia.calls.contains(.removeSecureData(category: InviteFixture.category, key: nonce))
  }
}

/// Whether `cues` holds a cue right now: a buffered one is read at once, and with none buffered the
/// read ends with its cancellation.
func holdsCue(_ cues: AsyncStream<Void>) async -> Bool {
  let read = Task { () -> Bool in
    var iterator = cues.makeAsyncIterator()
    return await iterator.next() != nil
  }
  read.cancel()
  return await read.value
}

extension Result {
  /// Kotlin's `isSuccess`.
  var succeeded: Bool {
    if case .success = self { return true }
    return false
  }

  /// The failure, Kotlin's `exceptionOrNull()`.
  var failureError: Failure? {
    if case .failure(let error) = self { return error }
    return nil
  }
}

extension Result where Failure == any Error {
  /// Kotlin's `exceptionOrNull()?.message`.
  var failureMessage: String? { failureError.flatMap(throwableMessage) }
}

/// An `Argon2Kdf` that hashes the secret and the salt: fast, and a function of both, which is all a
/// test that does not read the fixture's vectors needs of Argon2id.
struct HashArgon2: Argon2Kdf {
  func derive(secret: SecretBytes, salt: [UInt8], params: Argon2Params) async throws -> SecretBytes
  {
    SecretBytes(
      copying: Array(SHA256.hash(data: secret.withUnsafeBytes { Data($0) } + salt)))
  }
}

/// The BIP-39 list, for the tests of word codes.
enum WordCodeTestWords {
  static let list = Bip39Wordlist.english
}
