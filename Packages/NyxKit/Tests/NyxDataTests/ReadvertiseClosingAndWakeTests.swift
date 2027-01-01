import Foundation
import NyxDomain
import NyxFoundation
import NyxNetwork
import NyxPersistence
import NyxProtocol
import NyxPush
import NyxPushCore
import NyxTestSupport
import Testing
import os

@testable import NyxData

/// The re-advertise pass end to end, from database rows and the privacy level's push to the
/// advertise frames the mediator would receive (`docs/protocols/push.md`, "Advertise attributes and
/// hints"): ported from nyx-android's `ReadvertiseClosingAndWakeTest`.
/// - push coming back runs one more pass on a `push/1` connection, whose
///   advertises carry `wake: ["message"]` again, and none on any other connection;
/// - a PENDING DIRECT row that aged out of the invite TTL gets the closing advertise from the pass,
///   `wake: []` with no class, on a `push/1` connection only.
///
/// Real: the level's push (over a push state in a temporary folder, moved by the push registrar), the
/// pass, the routing repository, the attribute reader over a real database, the advertise writer
/// and the control plane. Faked: the socket and Navia, the registrar's own control channel, which
/// lists no `push/1` so it sends nothing, its APNs token and device push keys, and the invite and
/// whistle sources, which are empty.
@Suite(.timeLimit(.minutes(1)))
struct ReadvertiseClosingAndWakeTests {
  static let activeDID = "did:peer:2.Ez6LSactiveDid"
  static let agedOutDID = "did:peer:2.Ez6LSagedOutDid"
  static let peerDID = "did:peer:2.Ez6LSpeerDid"
  static let mediatorDID = "did:peer:2.EzMediatorDid"
  static let nonce = "nxOV5L-Q5IU1RQVVwZqaVg"
  static let connectionID = 5
  static let now: Int64 = 1_700_000_000_000
  static let agedOutAt = now - AppConstants.Invite.pendingRequestTTL.wholeMilliseconds - 60_000

  let storage: TestDatabase
  let correlator = ControlCorrelator()
  let mediator: FakeMediator
  let webSocketRepository = FakeWebSocketRepository()
  let folder = TemporaryFolder()
  let push = FakePushAllowance()
  let registrar: PushRegistrar
  let advertiser: MediatorAuthAdvertiser
  let routing: CountingRoutingRepository
  let pass: ReadvertiseReceiveDidsUseCase

  init() throws {
    storage = try TestDatabase()
    let store = PushStateStore(baseDirectory: folder.url.appending(path: "group"))
    registrar = PushRegistrar(
      control: SilentPushControl(), store: store,
      keys: DevicePushKeys(store: InMemoryPushKeyStore()),
      tokens: PushTokens(client: UnusedPushTokenClient(), store: store),
      wakeNotifier: ShowingWakeNotifier(), pushAllowed: push.read)
    mediator = FakeMediator(correlator: correlator)
    let storage = storage
    advertiser = MediatorAuthAdvertiser(
      controlClient: controlClient(
        correlator: correlator, mediator: mediator, mediatorDID: Self.mediatorDID),
      ringAuthority: FakeCallRingAuthority(),
      attributes: {
        ReceiveDidAttributesReader(
          conversationStore: storage.conversations, groupMemberStore: storage.groupMembers,
          now: { Self.now })
      },
      pushAllowed: push.read)
    routing = CountingRoutingRepository(
      MediatorRoutingRepositoryImpl(
        conversationStore: storage.conversations, groupMemberStore: storage.groupMembers,
        endedMemberships: EndedGroupMembershipStore(database: storage.database),
        mediatorAuthAdvertiser: advertiser, clock: ManualClock(wallMillis: Self.now)))
    pass = ReadvertiseReceiveDidsUseCase(
      inviteRepository: FakeInviteRepository(),
      mediatorRoutingRepository: routing, webSocketRepository: webSocketRepository,
      pushRegistration: registrar, mailboxRegistry: FakeMailboxRegistry())
  }

  // MARK: Push coming back

  @Test("push coming back re-advertises every DID with its message wake, once")
  func pushComingBackRestoresTheWake() async throws {
    // Given an ACTIVE chat on a push-1 connection, at a level without push
    try await rows(direct(Self.activeDID, .active))
    connected([.push])
    try await moveLevel(pushAllowed: false)

    // When the connection's pass runs
    let running = startReadvertising()
    defer { running.cancel() }
    #expect(await waitUntil { mediator.plaintexts.count == 1 })

    // Then its advertise keeps the class and wakes nothing
    #expect(mediator.plaintexts.count == 1)
    #expect(
      attributes(of: mediator.plaintexts[0], nonce: Self.nonce) == ["class": "chat", "wake": []])

    // When the level gets push again
    try await moveLevel(pushAllowed: true)
    #expect(await waitUntil { mediator.plaintexts.count == 2 })

    // Then one more pass gives the DID its message wake back on this connection
    let frame = try #require(mediator.plaintexts.last)
    #expect(frame.optString("from") == Self.activeDID)
    #expect(attributes(of: frame, nonce: Self.nonce) == ["class": "chat", "wake": ["message"]])
  }

  @Test("without push-1, push coming back sends nothing")
  func withoutPushComingBackSendsNothing() async throws {
    // Given an ACTIVE chat on a connection whose session lists no feature, at a level without push
    try await rows(direct(Self.activeDID, .active))
    connected([])
    try await moveLevel(pushAllowed: false)
    let running = startReadvertising()
    defer { running.cancel() }
    #expect(
      await waitUntil { routing.attributeChecks == 1 && mediator.plaintexts.count == 1 })

    // When
    try await moveLevel(pushAllowed: true)
    // The cue is taken and the connection asked, once in the pass and once for the cue
    #expect(await waitUntil { routing.attributeChecks == 2 })

    // Then the connection's own pass sent the binding alone, and nothing else went out
    #expect(bindingOnlyFrames == [["session"]])
  }

  // MARK: Aged-out PENDING DIRECT rows

  @Test("an aged-out PENDING DIRECT DID gets its closing advertise from the pass")
  func agedOutDidGetsTheClosingAdvertise() async throws {
    // Given an ACTIVE chat and a scanner-side row past the invite TTL, on a push-1 connection
    try await rows(
      direct(Self.activeDID, .active), direct(Self.agedOutDID, .pending, createdAt: Self.agedOutAt))
    connected([.push])

    // When
    _ = try await pass()

    // Then the live chat keeps its wake, and the aged-out DID gets wake [] with no class
    let frames = mediator.plaintexts
    #expect(frames.count == 2)
    let active = try #require(frames.first { $0.optString("from") == Self.activeDID })
    let agedOut = try #require(frames.first { $0.optString("from") == Self.agedOutDID })
    #expect(attributes(of: active, nonce: Self.nonce) == ["class": "chat", "wake": ["message"]])
    #expect(attributes(of: agedOut, nonce: Self.nonce) == ["wake": []])
  }

  @Test("without push-1 the pass leaves an aged-out PENDING DIRECT DID alone")
  func withoutPushAgedOutDidIsLeftAlone() async throws {
    // Given the same rows on a connection whose session lists no feature
    try await rows(
      direct(Self.activeDID, .active), direct(Self.agedOutDID, .pending, createdAt: Self.agedOutAt))
    connected([])

    // When
    let summary = try await pass()

    // Then the pass is one advertise, of the live chat, and it is the binding alone
    #expect(summary == .init(total: 1, failed: 0, skipped: 0))
    #expect(bindingOnlyFrames == [["session"]])
  }

  @Test(
    "a scan past its window that its accept turns ACTIVE is last advertised as a chat",
    arguments: [true, false])
  func acceptOfAnAgedOutScan(closingFirst: Bool) async throws {
    try await rows(direct(Self.agedOutDID, .pending, createdAt: Self.agedOutAt))
    connected([.push])
    let verification = ContactVerificationRepositoryImpl(
      conversationStore: storage.conversations, contactStore: storage.contacts,
      outboxStore: MessageControlOutboxStore(database: storage.database),
      transaction: GRDBTransactionRunner(database: storage.database), advertiser: advertiser,
      navia: RecordingDidKeyRemover(), folding: RecordingChatFolding(), shownCodes: { [] },
      parkMerge: { _, _, _ in false }, sessionCount: { _, _ in 1 },
      clock: ManualClock(wallMillis: Self.now), log: NyxLog(.contacts))
    func accept() async throws {
      let scan = "direct-\(Self.agedOutDID)"
      #expect(try await verification.activateScan(conversationId: scan, shown: false, pair: nil))
    }

    // The pass read the row while it waited, and writes the advertise before or after the accept
    #expect(try await routing.agedOutPendingDids() == [Self.agedOutDID])
    if !closingFirst { try await accept() }
    _ = try await routing.advertise(Self.agedOutDID, request: .changed)
    if closingFirst { try await accept() }

    #expect(await waitUntil { mediator.plaintexts.count == 2 })
    let last = try #require(mediator.plaintexts.last)
    #expect(attributes(of: last, nonce: Self.nonce) == ["class": "chat", "wake": ["message"]])
  }

  // MARK: - Fixtures

  /// The member names of the body of each advertise written so far.
  private var bindingOnlyFrames: [Set<String>] {
    mediator.plaintexts.map { Set($0.optJSONObject("body")?.keys ?? []) }
  }

  private func connected(_ features: Set<MediatorFeature>) {
    correlator.onAuthenticated(
      connectionID: Self.connectionID,
      session: MediatorSession(nonce: Self.nonce, features: features))
  }

  /// Moves the level to one that does or does not allow push, as the level's use case does.
  private func moveLevel(pushAllowed allowed: Bool) async throws {
    push.allowed = allowed
    try await registrar.pushAllowanceChanged(to: allowed)
  }

  /// `readvertiseUntilCancelled()` in a task of its own, as the connection's scope runs it.
  private func startReadvertising() -> Task<Void, any Error> {
    let pass = pass
    return Task { try await pass.readvertiseUntilCancelled() }
  }

  /// Stores the DIRECT rows `records`, each found by our DID on it.
  private func rows(_ records: ConversationRecord...) async throws {
    try await storage.conversations.insertConversations(records)
  }

  private func direct(
    _ ourDid: String, _ status: ConversationStatus, createdAt: Int64 = now
  ) -> ConversationRecord {
    conversationRecord(
      id: "direct-\(ourDid)", type: .direct, status: status,
      participants: [
        participant(Self.peerDID, "Sara", isCurrentUser: false, joinedAt: createdAt),
        participant(ourDid, "Me", isCurrentUser: true, joinedAt: createdAt),
      ], timestamp: createdAt)
  }
}

/// The real routing repository, counting how often the pass asks whether the connection lists
/// `push/1`, so a test can wait until a cue was taken.
final class CountingRoutingRepository: MediatorRoutingRepository {
  private let repository: any MediatorRoutingRepository
  private let checks = OSAllocatedUnfairLock(initialState: 0)

  init(_ repository: any MediatorRoutingRepository) {
    self.repository = repository
  }

  /// How many times `advertisesAttributes()` was asked.
  var attributeChecks: Int { checks.withLock { $0 } }

  func conversationReceiveDids() async throws -> [String] {
    try await repository.conversationReceiveDids()
  }

  func waitingReceiveDids(olderThan age: Duration) async throws -> [String] {
    try await repository.waitingReceiveDids(olderThan: age)
  }

  func scansEndAt() async throws -> [Int64] { try await repository.scansEndAt() }

  func agedOutPendingDids() async throws -> [String] {
    try await repository.agedOutPendingDids()
  }

  func endedGroupReceiveDids() async throws -> [String] {
    try await repository.endedGroupReceiveDids()
  }

  func advertisesAttributes() -> Bool {
    checks.withLock { $0 += 1 }
    return repository.advertisesAttributes()
  }

  func advertise(_ did: String, request: AdvertiseRequest) async throws -> AppResult<Void> {
    try await repository.advertise(did, request: request)
  }
}

/// The registrar's control channel on a connection without `push/1`: it sends nothing.
private struct SilentPushControl: PushControl {
  func listsPush() -> Bool { false }

  func listsApns() -> Bool { false }

  func connectionID() -> Int? { nil }

  func send(_ type: String, members: JSONObject, id: String) async throws -> ControlResult {
    .acked
  }
}

/// An APNs token client the registrar never reaches without `push/1`.
private struct UnusedPushTokenClient: PushTokenClient {
  func deleteToken() async throws {}
  func fetchToken() async throws -> String { "token" }
  func isRegistered() async -> Bool { false }
}

/// A wake notifier whose message wakes can show.
private struct ShowingWakeNotifier: WakeNotifier {
  func notifyWake(_ kinds: Set<NotificationKind>) {}
  func canShowMessageWakes() async -> Bool { true }
}
