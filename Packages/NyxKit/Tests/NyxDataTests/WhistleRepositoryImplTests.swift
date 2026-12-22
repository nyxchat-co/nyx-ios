import Foundation
import GRDB
import NyxDomain
import NyxNavia
import NyxNetwork
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxData
@testable import NyxFoundation
@testable import NyxPersistence

/// `WhistleRepositoryImpl` over a real database, with scripted ports around it: the handshake in
/// `docs/protocols/whistles.md`, "Handshake messages". The port of nyx-android's
/// `WhistleRepositoryImplTest`, case for case, with a cancelled caller, the closing advertise on
/// every exit that takes an open back, and the injected clock.
///
/// Three properties are what these tests exist to hold:
///
/// 1. **Nothing identifying leaves the device.** The `whistle-open` body is asserted field by
///    field, including the fields that must *not* be there.
/// 2. **An accept has to prove it belongs.** Nonce, organisation and recipient are each checked
///    independently, because any one of them left unchecked lets somebody who learned a whistle DID
///    take over the thread.
/// 3. **A half-open whistle is rolled back.** A user who was told the send failed must not be left
///    with a conversation that quietly exists.
///
/// Where Android's tests verify a DAO call, these read the rows the stores left in the database;
/// the Navia secure store is a map in memory behind the fake's stubs (`SecureStore`), and the
/// message repository's conversation create writes the row as the real one does.
@Suite(.timeLimit(.minutes(1)))
struct WhistleRepositoryImplTests {
  let storage: TestDatabase
  let orgDirectory = FakeOrgDirectoryRepository()
  let navia = FakeNaviaRepository()
  let secureStore = SecureStore()
  let wire = FakeWhistleWire()
  let messageRepository = FakeMessageRepository()
  private let userRepository = FakeUserRepository()
  let mediatorDids = FakeMediatorDidRepository()
  let whistleAttachments = FakeWhistleAttachmentsRepository()
  let clock = ManualClock(wallMillis: WhistleRepositoryImplFixture.now)
  let logs = RecordingLogSink()

  init() throws {
    storage = try TestDatabase()
    // The whistle's link is up: sends go through
    wire.carry(WhistleRepositoryImplFixture.whistleDid, up: true)
    orgDirectory.stub {
      $0.getOrganization = { id in
        KotlinText.equals(id, WhistleRepositoryImplFixture.orgId)
          ? .success(WhistleRepositoryImplFixture.organization())
          : .error(.generalError(message: "getOrganization is not stubbed"))
      }
    }
    navia.stub {
      $0.generateWhistleDID = { _, _ in .success(WhistleRepositoryImplFixture.whistleDid) }
      $0.packRouted = { _, _, _ in .success(WhistleRepositoryImplFixture.routedPacked) }
    }
    secureStore.install(on: navia)
    let conversations = storage.conversations
    messageRepository.stub {
      $0.createConversation = { conversation in
        try await conversations.insertConversation(ConversationMapper.toEntity(conversation))
        return conversation
      }
    }
  }

  var repository: WhistleRepositoryImpl { repositoryWith(navia) }

  /// The repository under test, wired to `navia`.
  func repositoryWith(
    _ navia: FakeNaviaRepository,
    mediatorOrigin: MediatorOriginConfig = MediatorOriginConfig(
      origin: WhistleRepositoryImplFixture.mediatorOrigin)
  ) -> WhistleRepositoryImpl {
    WhistleRepositoryImpl(
      orgDirectoryRepository: orgDirectory, naviaRepository: navia,
      whistleWire: wire, messageRepository: messageRepository,
      conversationStore: storage.conversations,
      messageStore: storage.messages, groupMemberStore: storage.groupMembers,
      userRepository: userRepository, whistleAttachments: whistleAttachments,
      transaction: GRDBTransactionRunner(database: storage.database),
      mediatorDidRepository: mediatorDids, mediatorDID: WhistleRepositoryImplFixture.mediatorDid,
      mediatorOrigin: mediatorOrigin, clock: clock,
      log: logs.log(.whistles))
  }

  // MARK: Opening

  @Test("should open a whistle and return the new conversation id")
  func opensWhistle() async throws {
    // When
    let result = await openLocally()

    // Then
    let conversationId = try #require(result.successValue)
    #expect(try capturedConversation().id == conversationId)
  }

  @Test("should send nothing when the whistle opens: the open leaves with the link")
  func opensLocalFirst() async throws {
    // When the whistle opens, with the link not up yet
    let result = await openLocally()

    // Then the thread and its first message exist, the link is woken, and nothing is sent
    #expect(result.successValue != nil)
    #expect(
      try await storedMessages().map(\.content) == [WhistleRepositoryImplFixture.firstMessage])
    #expect(wire.sent.isEmpty)
    #expect(wire.calls.contains(.wake(WhistleRepositoryImplFixture.whistleDid)))
  }

  @Test("should send the open, and only the open, when the link comes up")
  func sendsOpenOnLinkUp() async throws {
    // Given a whistle opened locally
    _ = await openLocally()

    // When its link authenticates
    try await repository.onLinkUp(whistleDid: WhistleRepositoryImplFixture.whistleDid)

    // Then the open went to the opener DID on the whistle's own link, and the link is held for the
    // accept
    let sent = try #require(wire.sent.first)
    #expect(wire.sent.count == 1)
    #expect(sent.whistleDid == WhistleRepositoryImplFixture.whistleDid)
    #expect(sent.to == WhistleRepositoryImplFixture.openerDid)
    #expect(wire.calls.contains(.holdFor(WhistleRepositoryImplFixture.whistleDid)))
    let record = try JSONObject(parsing: try capturedSecureWrite(try capturedNonce()))
    #expect(record.optBoolean("open_confirmed", fallback: false))
  }

  @Test("should send the same open again, under the same id, until the mediator ACKs it")
  func resendsOwedOpenUnderOneId() async throws {
    // Given an open the mediator did not answer
    wire.answer = .timedOut
    _ = await openLocally()
    try await repository.onLinkUp(whistleDid: WhistleRepositoryImplFixture.whistleDid)

    // When the link comes up again
    wire.answer = .acked
    try await repository.onLinkUp(whistleDid: WhistleRepositoryImplFixture.whistleDid)

    // Then the same message went twice and the third link-up sends nothing more
    let ids = try capturedPackedEnvelopes().map { try JSONObject(parsing: $0).optString("id") }
    #expect(ids.count == 2)
    #expect(ids[0] == ids[1])
    try await repository.onLinkUp(whistleDid: WhistleRepositoryImplFixture.whistleDid)
    #expect(wire.sent.count == 2)
  }

  @Test("should keep the open owed and the conversation when the send is not answered")
  func keepsAnUnconfirmedOpen() async throws {
    // Given the mediator's answer does not come: the organisation may already have the open
    wire.answer = .timedOut

    // When
    let result = await open()

    // Then an accept that comes still finds its record and its thread
    #expect(result.appError == nil)
    let conversationId = try capturedConversation().id
    let nonce = try capturedNonce()
    #expect(try await storage.conversations.getConversationById(conversationId) != nil)
    #expect(!navia.calls.contains(.removeSecureData(category: "pending_whistles", key: nonce)))
    #expect(!wire.calls.contains(.holdFor(WhistleRepositoryImplFixture.whistleDid)))
  }

  @Test("should mint the whistle DID routed through the mediator")
  func mintsRoutedDid() async throws {
    // When
    _ = await open()

    // Then a whistle DID with no routing keys would have no delivery path back
    let routingKeys = navia.calls.compactMap { call -> [String]? in
      guard case .generateWhistleDID(_, let routingKeys) = call else { return nil }
      return routingKeys
    }
    #expect(routingKeys.count == 1)
    #expect(routingKeys.first?.count == 1)
  }

  @Test("should mint the whistle DID with the configured mediator origin as its service endpoint")
  func mintsDidWithMediatorOrigin() async throws {
    // When
    _ = await open()

    // Then
    let minted = navia.calls.filter { if case .generateWhistleDID = $0 { true } else { false } }
    #expect(
      minted == [
        .generateWhistleDID(
          serviceEndpoint: WhistleRepositoryImplFixture.mediatorOrigin,
          routingKeys: [WhistleRepositoryImplFixture.mediatorDid])
      ])
  }

  @Test("should never mint a DID the main socket could carry")
  func neverMintsAMainSocketDid() async throws {
    // When
    _ = await open()

    // Then the account is made through the whistle registry, never the plain generator
    #expect(!navia.calls.contains { if case .generateDID = $0 { true } else { false } })
  }

  @Test("should open nothing when the mediator origin is not configured")
  func opensNothingWithoutAnOrigin() async throws {
    // When
    let result = await Self.open(
      repositoryWith(navia, mediatorOrigin: MediatorOriginConfig(origin: nil)))

    // Then no DID is minted or sent from, and no conversation is left behind
    guard case .error = result else {
      Issue.record("Expected an error but was \(result)")
      return
    }
    #expect(!navia.calls.contains { if case .generateWhistleDID = $0 { true } else { false } })
    #expect(wire.sent.isEmpty && wire.calls.isEmpty)
    #expect(try capturedConversations().isEmpty)
  }

  @Test("should build the open envelope exactly as the protocol defines it")
  func buildsOpenEnvelope() async throws {
    // When
    _ = await open()

    // Then
    let envelope = try JSONObject(parsing: try capturedPackedEnvelope())
    #expect(envelope.optString("type") == "https://didcomm.org/navia-whistle/2.0/open")
    #expect(envelope.optString("from") == WhistleRepositoryImplFixture.whistleDid)
    #expect(envelope.optJSONArray("to")?.count == 1)
    #expect(envelope.optJSONArray("to")?.optString(0) == WhistleRepositoryImplFixture.openerDid)

    let body = try #require(envelope.optJSONObject("body"))
    #expect(body.optString("org_id") == WhistleRepositoryImplFixture.orgId)
    #expect(body.optString("protocol") == "2.0")
    // No text: the opener DID's key lives on the gateway, so nothing the source writes goes there
    #expect(body.opt("text") == nil)
    #expect(!(try capturedPackedEnvelope()).contains(WhistleRepositoryImplFixture.firstMessage))
  }

  @Test("should put nothing identifying in the open body")
  func putsNothingIdentifying() async throws {
    // Given a device with a profile name that must never travel
    userRepository.stub { $0.getCurrentUser = { WhistleRepositoryImplFixture.user("Bojana") } }

    // When
    _ = await open()

    // Then the body carries exactly three fields and no text, clock, name or device information
    let body = try #require(
      try JSONObject(parsing: try capturedPackedEnvelope()).optJSONObject("body"))
    #expect(Set(body.keys) == ["org_id", "nonce", "protocol"])
    #expect(!(try capturedPackedEnvelope()).contains("Bojana"))
  }

  @Test("should carry a 32-byte base64url nonce")
  func carriesNonce() async throws {
    // When
    _ = await open()

    // Then 32 bytes unpadded base64url is 43 characters, and the alphabet is URL-safe
    let nonce = try capturedNonce()
    #expect(nonce.utf16.count == 43)
    #expect(try nonce.wholeMatch(of: Regex("[A-Za-z0-9_-]{43}")) != nil)
    #expect(Base64Url.decode(nonce)?.count == 32)
  }

  @Test("should create a pending whistle conversation naming the organisation")
  func createsPendingConversation() async throws {
    // When
    _ = await open()

    // Then
    let conversation = try capturedConversation()
    #expect(conversation.type == .whistle)
    #expect(conversation.status == .pending)
    #expect(conversation.name == WhistleRepositoryImplFixture.orgName)
    #expect(conversation.orgId == WhistleRepositoryImplFixture.orgId)
    #expect(conversation.avatarUrl == WhistleRepositoryImplFixture.logoUrl)

    // Me on the fresh whistle DID, the organisation on its public opener DID until it accepts
    #expect(
      conversation.participants.filter(\.isCurrentUser).map(\.userId) == [
        WhistleRepositoryImplFixture.whistleDid
      ])
    #expect(
      conversation.participants.filter { !$0.isCurrentUser }.map(\.userId) == [
        WhistleRepositoryImplFixture.openerDid
      ])
  }

  @Test("should store the first message queued as sending under an id of its own")
  func storesFirstMessage() async throws {
    // When
    _ = await open()

    // Then the row has its own id, not the open's, and waits for the accept to name a thread DID
    let stored = try await storedMessages()
    #expect(stored.count == 1)
    #expect(
      stored.first?.id != (try JSONObject(parsing: try capturedPackedEnvelope()).optString("id")))
    #expect(try WhistleRepositoryImplFixture.isUUIDv4(try #require(stored.first?.id)))
    #expect(stored.first?.content == WhistleRepositoryImplFixture.firstMessage)
    #expect(stored.first?.status == MessageStatus.sending.rawValue)
    #expect(stored.first?.senderId == WhistleRepositoryImplFixture.whistleDid)
  }

  @Test("no log line of a failed open send carries a DID, the failure's text or a throwable")
  func failedSendLogsNoDid() async throws {
    // Given a wire that fails on send, its text naming the opener's DID
    wire.failure = TestFailure("not connected for \(WhistleRepositoryImplFixture.openerDid)")

    // When
    _ = await open()

    // Then the failure is logged by type only
    let warnings = logs.messages(at: .warning)
    #expect(warnings.contains("The whistle open was not sent: TestFailure"), "\(warnings)")
    #expect(
      (warnings + logs.messages(at: .error)).allSatisfy {
        !$0.contains("did:") && !$0.contains("not connected")
      })
  }

  @Test("should record the pending whistle keyed by its nonce before sending")
  func recordsPendingWhistle() async throws {
    // When
    _ = await open()

    // Then
    let record = try JSONObject(parsing: try capturedSecureWrite(try capturedNonce()))
    #expect(record.optString("whistle_did") == WhistleRepositoryImplFixture.whistleDid)
    #expect(record.optString("org_id") == WhistleRepositoryImplFixture.orgId)
    #expect(record.optString("opener_did") == WhistleRepositoryImplFixture.openerDid)
    #expect(record.optString("conversation_id") == (try capturedConversation().id))
  }
}

/// A hello sender that notes what `look` answered when it was asked to send, and takes the hello.
final class ObservingHelloSender: RatchetHelloSending {
  private let look: @Sendable () async -> String?
  private let state = OSAllocatedUnfairLock(initialState: [String]())

  /// One entry per hello: the peer it went to and what `look` answered, separated by a space.
  var seen: [String] { state.withLock { $0 } }

  init(look: @escaping @Sendable () async -> String?) {
    self.look = look
  }

  func sendHello(ourDid: String, peerDid: String) async throws -> Bool {
    let observed = await look()
    state.withLock { $0.append("\(peerDid) \(observed ?? "?")") }
    return true
  }
}

/// The constants and builders of `WhistleRepositoryImplTests`: the companion object of Android's
/// test.
enum WhistleRepositoryImplFixture {
  static let now: Int64 = 1_790_000_000_000

  static let orgId = "org_demo_news"
  static let orgName = "Demo News"
  static let openerDid = "did:peer:2.Ez6LSopener"
  static let logoUrl = "https://mediator.example.org/orgs/org_demo_news/logo.png"

  static let whistleDid = "did:peer:2.Ez6LSwhistle"
  static let secondWhistleDid = "did:peer:2.Ez6LSwhistle2"
  static let threadDid = "did:peer:2.Ez6LSthread"
  static let otherDid = "did:peer:2.Ez6LSother"
  /// The new thread DIDs of a rebind.
  static let newThreadDid = "did:peer:2.Ez6LSnewthread"
  static let secondNewThreadDid = "did:peer:2.Ez6LSnewthread2"
  static let mediatorDid = "did:peer:2.Ez6LSmediator"
  /// The mediator origin the repository mints its whistle DIDs with.
  static let mediatorOrigin = "https://mediator.example.org"

  static let conversationId = "conversation-1"
  static let secondConversationId = "conversation-2"

  static let nonce = "AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA"
  static let secondNonce = "BBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBBB"
  static let expiredNonce = "CCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCCC"

  static let acceptId = "accept-message-id"
  static let closeId = "close-message-id"

  static let firstMessage = "There is something you should know."
  static let autoReply = "Thanks - a journalist will read this within 2 working days."
  static let closeNote = "Thank you. We have what we need."
  static let packed = "packed-didcomm-envelope"
  static let routedPacked = RoutedFrame(frame: packed, ackId: "ack-of:\(packed)")

  /// Ids outside `docs/protocols/whistles.md`, "Transport: one socket over Tor per whistle": empty,
  /// 129 characters, whitespace, non-ASCII, U+0000, DEL.
  static let outOfRangeIds = [
    "", String(repeating: "a", count: 129), "has space", "ümlaut", "nul\u{0}", "del\u{7F}",
  ]

  /// Whether `id` has the shape the app mints, a lowercase UUID v4; `WireLimitsTests` pins that it
  /// fits the whistles protocol id limits.
  static func isUUIDv4(_ id: String) throws -> Bool {
    try id.wholeMatch(
      of: Regex("[0-9a-f]{8}-[0-9a-f]{4}-4[0-9a-f]{3}-[89ab][0-9a-f]{3}-[0-9a-f]{12}")) != nil
  }

  static func organization(active: Bool = true) -> Organization {
    Organization(
      id: orgId, name: orgName, description: "Investigations desk.", kind: "media",
      topics: ["corruption"], did: openerDid, logoUrl: logoUrl, website: nil, verified: true,
      verification: nil, languages: ["en", "sr"], countries: [], responseTimeHint: nil,
      active: active, policyUrl: nil, retentionDays: 90)
  }

  static func user(_ displayName: String) -> User {
    User(displayName: displayName, avatar: nil, biometricsEnabled: false)
  }

  static func pendingEntity(
    conversationId: String = conversationId,
    whistleDid: String = whistleDid,
    peerDid: String = openerDid,
    status: ConversationStatus = .pending,
    isMuted: Bool = false,
    type: ConversationType = .whistle
  ) -> ConversationRecord {
    ConversationMapper.toEntity(
      Conversation(
        id: conversationId,
        name: orgName,
        participants: [
          Participant(
            userId: whistleDid, displayName: "", avatarUrl: nil, role: .member, joinedAt: 0,
            isCurrentUser: true),
          Participant(
            userId: peerDid, displayName: orgName, avatarUrl: logoUrl, role: .member, joinedAt: 0,
            isCurrentUser: false),
        ],
        lastMessage: nil, unreadCount: 0, isPinned: false, mutedUntil: isMuted ? .max : nil,
        createdAt: 0,
        updatedAt: 0, type: type, status: status, avatarUrl: logoUrl, orgId: orgId))
  }

  /// A contact's 1:1 chat whose peer is the thread DID.
  static func directRow() -> ConversationRecord {
    conversationRecord(
      id: "direct-1",
      participants: [
        participant("did:peer:2.Ez6LSmine", "", isCurrentUser: true),
        participant(threadDid, "Ana", isCurrentUser: false),
      ])
  }

  static func acceptJson(
    nonce: String = nonce,
    orgId: String = orgId,
    recipient: String = whistleDid,
    autoReply: String? = nil,
    from: String = openerDid,
    threadDid: String? = threadDid,
    id: String = acceptId,
    attachments: Bool = false,
    withBundle: Bool = true
  ) -> String {
    var body = JSONObject()
    body.put("org_id", orgId)
    body.put("nonce", nonce)
    body.put("thread_id", "wh_01J")
    if let threadDid { body.put("thread_did", threadDid) }
    // The thread's keys for the Olm session
    if withBundle { body.put("rk", testInviterBundle.encoded()) }
    body.put("org_name", orgName)
    if let autoReply { body.put("auto_reply", autoReply) }
    if attachments {
      body.put("features", JSONArray(["attachments/1"]))
      var offer = JSONObject()
      offer.put("send", JSONArray(["image"]))
      offer.put("receive", JSONArray(["image", "voice", "file"]))
      offer.put("max_bytes", Int64(104_857_600))
      body.put("attachments", offer)
    }
    var message = JSONObject()
    message.put("id", id)
    message.put("type", "https://didcomm.org/navia-whistle/2.0/accept")
    message.put("from", from)
    message.put("to", JSONArray([recipient]))
    message.put("body", body)
    return message.serialized() ?? ""
  }

  static func closeJson(note: String? = nil, from: String = threadDid, id: String = closeId)
    -> String
  {
    var body = JSONObject()
    body.put("thread_id", "wh_01J")
    body.put("reason", "resolved")
    if let note { body.put("note", note) }
    var message = JSONObject()
    message.put("id", id)
    message.put("type", "https://didcomm.org/navia-whistle/1.0/close")
    message.put("from", from)
    message.put("to", JSONArray([whistleDid]))
    message.put("body", body)
    return message.serialized() ?? ""
  }

  /// The close the gateway sends from the opener DID, `to` the whistle DID (F.1).
  static func openerCloseJson(
    from: String = openerDid,
    to: String = whistleDid,
    orgId: String? = orgId,
    threadDid: String? = threadDid,
    note: String? = nil,
    id: String = closeId
  ) -> String {
    var body = JSONObject()
    if let orgId { body.put("org_id", orgId) }
    if let threadDid { body.put("thread_did", threadDid) }
    body.put("reason", "resolved")
    if let note { body.put("note", note) }
    var message = JSONObject()
    message.put("id", id)
    message.put("type", "https://didcomm.org/navia-whistle/1.0/close")
    message.put("from", from)
    message.put("to", JSONArray([to]))
    message.put("body", body)
    return message.serialized() ?? ""
  }

  /// The directory as the device cached it: the organisation, listed under its opener DID.
  static func cachedDirectory() -> AsyncStream<OrgDirectory?> {
    AsyncStream { continuation in
      continuation.yield(cachedDirectoryValue())
      continuation.finish()
    }
  }

  static func cachedDirectoryValue() -> OrgDirectory {
    OrgDirectory(
      version: 1, generatedAt: "2026-11-27T00:00:00Z", expiresAt: 1_798_329_600_000,
      orgs: [organization()], keyId: "k1")
  }

  /// The `thread-rebind` of `docs/protocols/whistles.md`, "Handshake messages" as the pipeline
  /// hands it to the handler: from the thread DID, to the whistle DID, inside the ratchet, with the
  /// body an object. Each parameter can name something else, or (a double optional) leave its
  /// member out.
  static func rebindJson(
    from: String? = threadDid,
    to: String? = whistleDid,
    newThreadDid: String? = newThreadDid,
    bundle: PeerBundle = testInviterBundle,
    rk: JSONValue?? = nil,
    body: JSONValue?? = nil,
    channel: String? = InboundChannel.ratchet,
    extraBodyMember: Bool = false,
    id: String = "rebind-message-id"
  ) -> String {
    var message = JSONObject()
    message.put("id", id)
    message.put("type", "https://didcomm.org/navia-whistle/2.0/thread-rebind")
    if let from { message.put("from", from) }
    if let to { message.put("to", JSONArray([to])) }
    if let channel { message.put(InboundChannel.fieldChannel, channel) }
    if let body {
      message["body"] = body
    } else {
      var members = JSONObject()
      if let newThreadDid { members.put("thread_did", newThreadDid) }
      if let rk {
        members["rk"] = rk
      } else {
        members["rk"] = .object(bundle.encoded())
      }
      if extraBodyMember { members.put("note", "later") }
      message["body"] = .object(members)
    }
    return message.serialized() ?? ""
  }

  /// The stored form of the pending-whistle index.
  static func indexPayload(_ entries: (String, Int64)...) -> String {
    indexPayload(entries)
  }

  static func indexPayload(_ entries: [(String, Int64)]) -> String {
    var array = JSONArray()
    for (nonce, createdAt) in entries {
      var entry = JSONObject()
      entry.put("nonce", nonce)
      entry.put("created_at", createdAt)
      array.put(.object(entry))
    }
    var payload = JSONObject()
    payload.put("entries", array)
    return payload.serialized() ?? ""
  }

  /// The nonces an index payload names.
  static func noncesIn(_ payload: String) throws -> Set<String> {
    let array = try JSONObject(parsing: payload).optJSONArray("entries") ?? JSONArray()
    return Set((0..<array.count).compactMap { array.optJSONObject($0)?.optString("nonce") })
  }
}

/// The Navia secure store in memory, behind a `FakeNaviaRepository`'s stubs: what Android's test
/// stubs on its mocked `NaviaRepository` (every write succeeds, an update included), with what is
/// written read back.
///
/// It can hold one read of the pending index until released, taking the value before it waits, as
/// Android's `SuspendingNaviaStore` does: a slow read returns the value as it was when the read
/// began, not as it is when the result arrives, which is exactly how a read-modify-write goes stale
/// against real storage. It can also hold the first store of a pending record until released, the
/// record already written.
final class SecureStore: Sendable {
  private struct State: Sendable {
    var values: [String: String]
    var indexReads = 0
    /// The index read, counted from 1, that waits for `releaseParkedIndexRead()`.
    var parkedIndexRead: Int?
    var parksFirstRecordStore = false
  }

  private let state: OSAllocatedUnfairLock<State>
  private let parkedIndexReadReleased = TestGate()
  private let recordStoreReleased = TestGate()

  /// Opens once the parked index read has started.
  let parkedIndexReadStarted = TestGate()

  /// Opens once the first store of a pending record has written it and parked.
  let recordStoreStarted = TestGate()

  init(_ values: [String: String] = [:]) {
    state = OSAllocatedUnfairLock(initialState: State(values: values))
  }

  /// The keys stored.
  var keys: [String] { state.withLock { Array($0.values.keys) } }

  /// The value under `key`, or nil.
  func value(_ key: String) -> String? {
    state.withLock { $0.values[key] }
  }

  /// Stores `value` under `key`.
  func set(_ key: String, _ value: String) {
    state.withLock { $0.values[key] = value }
  }

  /// Makes the first read of the pending index wait for `releaseParkedIndexRead()`.
  func parkFirstIndexRead() {
    state.withLock { $0.parkedIndexRead = 1 }
  }

  /// Makes the next read of the pending index wait for `releaseParkedIndexRead()`.
  func parkNextIndexRead() {
    state.withLock { $0.parkedIndexRead = $0.indexReads + 1 }
  }

  /// Lets the parked index read return.
  func releaseParkedIndexRead() {
    parkedIndexReadReleased.open()
  }

  /// Makes the first store of a key other than the index wait, once written, for
  /// `releaseRecordStore()`.
  func parkFirstRecordStore() {
    state.withLock { $0.parksFirstRecordStore = true }
  }

  /// Lets the parked record store return.
  func releaseRecordStore() {
    recordStoreReleased.open()
  }

  /// Answers `navia`'s secure-data members from this store.
  func install(on navia: FakeNaviaRepository) {
    navia.stub { stubs in
      stubs.getSecureData = { _, key in await self.read(key) }
      stubs.storeSecureData = { _, key, value in await self.store(key, value) }
      stubs.updateSecureData = { _, key, value in
        self.set(key, value)
        return .success(())
      }
      stubs.removeSecureData = { _, key in
        _ = self.state.withLock { $0.values.removeValue(forKey: key) }
        return .success(())
      }
    }
  }

  private func store(_ key: String, _ value: String) async -> AppResult<Void> {
    let parks = state.withLock { state -> Bool in
      state.values[key] = value
      guard key != WhistleRepositoryImpl.pendingIndexKey, state.parksFirstRecordStore else {
        return false
      }
      state.parksFirstRecordStore = false
      return true
    }
    if parks {
      recordStoreStarted.open()
      try? await recordStoreReleased.wait()
    }
    return .success(())
  }

  private func read(_ key: String) async -> AppResult<String?> {
    let (snapshot, parks) = state.withLock { state -> (String?, Bool) in
      let snapshot = state.values[key]
      guard key == WhistleRepositoryImpl.pendingIndexKey else { return (snapshot, false) }
      state.indexReads += 1
      return (snapshot, state.parkedIndexRead == state.indexReads)
    }
    if parks {
      parkedIndexReadStarted.open()
      try? await parkedIndexReadReleased.wait()
    }
    return .success(snapshot)
  }
}
