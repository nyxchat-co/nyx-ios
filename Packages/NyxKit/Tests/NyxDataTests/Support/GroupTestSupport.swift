import Foundation
import NyxDomain
import NyxFoundation
import NyxLogicTestSupport
import NyxNavia
import NyxNetwork
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxData

/// `NaviaManager` as the group tests see it, where nyx-android's mock it: each minted DID is the
/// next of `mint(_:)`'s, the last one again once they run out; every pack and key deletion is kept,
/// and answered by a stub.
final class GroupFakeNavia: GroupNaviaManaging {
  /// One `packRouted(_:from:to:)`.
  struct Pack: Equatable, Sendable {
    let message: String
    let from: String
    let to: String
  }

  /// One `generateDid(uri:routingKeys:)`: the service endpoint and the routing keys it was asked
  /// to mint with.
  struct Mint: Equatable, Sendable {
    let uri: String
    let routingKeys: [String]
  }

  private struct State {
    var dids: [String] = []
    var generated: [String] = []
    var mints: [Mint] = []
    var packs: [Pack] = []
    var removals: [String] = []
    var pack: @Sendable (Pack) async throws -> String = { "packed-for:\($0.to)" }
    var removeKeys: @Sendable (String) async throws -> Void = { _ in }
    var noSession: Set<String> = []
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  /// The DIDs `generateDid(uri:routingKeys:)` mints, in turn.
  func mint(_ dids: String...) {
    state.withLock { $0.dids = dids }
  }

  /// How `packRouted(_:from:to:)` answers from now on.
  func answerPacks(_ pack: @escaping @Sendable (Pack) async throws -> String) {
    state.withLock { $0.pack = pack }
  }

  /// How `removeDidKeysIfOpen(_:)` answers from now on.
  func answerRemovals(_ removeKeys: @escaping @Sendable (String) async throws -> Void) {
    state.withLock { $0.removeKeys = removeKeys }
  }

  /// The pair has its session now.
  func clearAwaitingSession(from: String, to: String) {
    state.withLock { _ = $0.noSession.remove("\(from)>\(to)") }
  }

  /// The pairs that wait for a ratchet session: a pack for them throws `RatchetNoSessionError`.
  func setAwaitingSession(from: String, to: String) {
    state.withLock { _ = $0.noSession.insert("\(from)>\(to)") }
  }

  /// The DIDs minted so far.
  var generated: [String] { state.withLock { $0.generated } }

  /// What every `generateDid(uri:routingKeys:)` so far was asked to mint with, whether a DID was
  /// stubbed for it or not.
  var mints: [Mint] { state.withLock { $0.mints } }

  /// Every pack so far, oldest first, whether it succeeded or not.
  var packs: [Pack] { state.withLock { $0.packs } }

  /// Every DID handed to `removeDidKeysIfOpen(_:)` so far, whether it succeeded or not.
  var removals: [String] { state.withLock { $0.removals } }

  /// Forgets the calls so far, as Mockito's `clearInvocations`.
  func clearCalls() {
    state.withLock { state in
      state.generated = []
      state.mints = []
      state.packs = []
      state.removals = []
    }
  }

  func generateDid(uri: String, routingKeys: [String]) async throws -> String {
    try state.withLock { state in
      state.mints.append(Mint(uri: uri, routingKeys: routingKeys))
      guard let did = state.dids.count > 1 ? state.dids.removeFirst() : state.dids.first else {
        throw TestFailure("generateDid is not stubbed")
      }
      state.generated.append(did)
      return did
    }
  }

  func packRouted(_ message: String, from: String, to: String) async throws -> RoutedFrame {
    let pack = Pack(message: message, from: from, to: to)
    let (answer, awaits) = state.withLock { state in
      state.packs.append(pack)
      return (state.pack, state.noSession.contains("\(from)>\(to)"))
    }
    if awaits { throw RatchetNoSessionError() }
    let frame = try await answer(pack)
    return RoutedFrame(frame: frame, ackId: Self.ackID(of: frame))
  }

  /// The forward id a packed `frame` carries: the mediator's ACK of it names this.
  static func ackID(of frame: String) -> String { "ack-of:\(frame)" }

  func removeDidKeysIfOpen(_ did: String) async throws {
    let answer = state.withLock { state in
      state.removals.append(did)
      return state.removeKeys
    }
    try await answer(did)
  }
}

/// The repository's transactions on the real database, counted, with a hook that runs once right
/// before the next one opens: what another delivery commits between a check made outside a
/// transaction and the transaction itself, as nyx-android's tests stage it. The next outermost one
/// can also be made to fail as its block returns, which rolls back every write it made.
final class GroupTestTransactions: DatabaseTransactionRunner {
  private struct State {
    var depth = 0
    var opened = 0
    var hook: (@Sendable () async throws -> Void)?
    var failNextAtEnd = false
  }

  private let runner: GRDBTransactionRunner
  private let state = OSAllocatedUnfairLock(initialState: State())

  init(database: NyxDatabase) {
    runner = GRDBTransactionRunner(database: database)
  }

  /// Whether a transaction is open right now.
  var isOpen: Bool { state.withLock { $0.depth > 0 } }

  /// How many transactions have opened so far.
  var opened: Int { state.withLock { $0.opened } }

  /// Runs `hook` once, right before the next transaction opens, outside it.
  func beforeNext(_ hook: @escaping @Sendable () async throws -> Void) {
    state.withLock { $0.hook = hook }
  }

  /// Makes the next outermost transaction throw `TestFailure` once its block has returned, so it
  /// rolls back instead of committing.
  func failNextAtEnd() {
    state.withLock { $0.failNextAtEnd = true }
  }

  func run<R>(isolation: isolated (any Actor)?, _ block: () async throws -> R) async throws -> R {
    let hook = state.withLock { state in
      defer { state.hook = nil }
      return state.hook
    }
    if let hook { try await hook() }
    let fails = state.withLock { state in
      let fails = state.depth == 0 && state.failNextAtEnd
      if fails { state.failNextAtEnd = false }
      state.depth += 1
      state.opened += 1
      return fails
    }
    defer { state.withLock { $0.depth -= 1 } }
    return try await runner.run(isolation: isolation) {
      let value = try await block()
      if fails { throw TestFailure("transaction rolled back at its end") }
      return value
    }
  }
}

/// `GroupRepositoryImpl` over a real database of its own, with Navia, the socket, the
/// profile and the advertiser faked, and the real inbound group handler over it: the shape of
/// nyx-android's group repository tests, whose DAOs are Room's own or mocks.
///
/// The wall clock stands still at `GroupHarness.now` unless a test moves it.
final class GroupHarness: Sendable {
  static let mediatorDID = "did:peer:2.EzMediator"
  static let now: Int64 = 1_700_000_000_000
  /// The mediator origin the repository mints its group DIDs with, unless a test gives another.
  static let mediatorOrigin = "https://mediator.example.org"

  let testDatabase: TestDatabase
  let navia = GroupFakeNavia()
  let naviaRepository = FakeNaviaRepository()
  let webSocket = FakeWebSocketRepository(connected: true)
  let users = FakeUserRepository()
  let advertiser = FakeMediatorAdvertising()
  let clock = ManualClock(wallMillis: GroupHarness.now)
  let transactions: GroupTestTransactions
  let sink = RecordingLogSink()
  let controlOutbox = FakeControlOutboxRepository()
  let funding = FakePayFunding()
  let absence = FakeOwnAbsence()
  let repository: GroupRepositoryImpl
  let handler: IncomingGroupMessageHandler

  /// `mailboxWire` carries the DIDs that are mailboxes; without one every DID is on the main socket.
  /// `groupMoves` answers for a group that is moving.
  init(
    mediatorOrigin: MediatorOriginConfig = MediatorOriginConfig(
      origin: GroupHarness.mediatorOrigin),
    mailboxWire: (any WhistleWire)? = nil,
    groupMoves: (@Sendable () -> any GroupMoveLeave)? = nil,
    isolated: any IsolatedMailboxes = NoIsolatedMailboxes(),
    draw: @escaping @Sendable () -> Double = { 0 }
  )
    throws
  {
    let testDatabase = try TestDatabase()
    let database = testDatabase.database
    self.testDatabase = testDatabase
    transactions = GroupTestTransactions(database: database)
    repository = GroupRepositoryImpl(
      database: database, naviaManager: navia, naviaRepository: naviaRepository,
      webSocketRepository: webSocket, userRepository: users, transaction: transactions,
      mediatorAuthAdvertiser: advertiser,
      mediatorDID: Self.mediatorDID, mediatorOrigin: mediatorOrigin, clock: clock,
      log: sink.log(.groups), controlOutbox: { [controlOutbox] in controlOutbox },
      isolated: isolated, mailboxWire: mailboxWire, payFunding: funding, groupMoves: groupMoves,
      devices: testDatabase.devices, catchUps: absence, draw: draw)
    handler = IncomingGroupMessageHandler(
      groupRepository: repository, pendingFrames: RecordingPendingGroupFrames(),
      messageDeletion: FakeMessageDeletionRepository())
    naviaRepository.stub {
      $0.packRouted = { _, _, _ in .success(RoutedFrame(frame: "packed", ackId: "ack-of:packed")) }
    }
  }

  var database: NyxDatabase { testDatabase.database }
  var invites: GroupInviteStore { GroupInviteStore(database: database) }
  var members: GroupMemberStore { GroupMemberStore(database: database) }
  var conversations: ConversationStore { ConversationStore(database: database) }
  var messages: MessageStore { MessageStore(database: database) }
  var rosterOutbox: GroupRosterOutboxStore { GroupRosterOutboxStore(database: database) }
  var leaveOutbox: GroupLeaveOutboxStore { GroupLeaveOutboxStore(database: database) }
  var removeOutbox: GroupRemoveOutboxStore { GroupRemoveOutboxStore(database: database) }
  var answerOutbox: GroupInviteAnswerOutboxStore {
    GroupInviteAnswerOutboxStore(database: database)
  }
  var pendingRemovals: GroupPendingRemovalStore { GroupPendingRemovalStore(database: database) }
  var endedMemberships: EndedGroupMembershipStore { EndedGroupMembershipStore(database: database) }

  /// Hands `frame` to the inbound group handler.
  @discardableResult
  func handle(_ frame: String) async throws -> Bool {
    try await handler.handleMessage(frame)
  }

  /// One pass of the reconnect sweep, as nyx-android's tests run
  /// `RetryPendingGroupFramesUseCase(repository, webSocketRepository)()`.
  func sweep() async throws {
    _ = try await RetryPendingGroupFramesUseCase(
      groupRepository: repository, webSocketRepository: webSocket)()
  }

  /// Forgets the calls on Navia, the socket and the advertiser so far, as Mockito's
  /// `clearInvocations`: the accessors below list only the calls made after it.
  func clearCalls() {
    navia.clearCalls()
    let counts = (webSocket.calls.count, naviaRepository.calls.count, advertiser.advertises.count)
    cleared.withLock { $0 = counts }
  }

  private let cleared = OSAllocatedUnfairLock(
    initialState: (socket: 0, repository: 0, advertises: 0))

  /// Every frame handed to `sendRouted(_:)` or `sendRoutedUnconfirmed(_:)` since the calls were
  /// last cleared.
  var sentMessages: [String] {
    socketCalls.compactMap {
      switch $0 {
      case .sendRouted(let frame), .sendRoutedUnconfirmed(let frame): frame.frame
      default: nil
      }
    }
  }

  /// Every advertise since the calls were last cleared.
  var advertises: [FakeMediatorAdvertising.Advertise] {
    Array(advertiser.advertises.dropFirst(cleared.withLock { $0.advertises }))
  }

  private var socketCalls: ArraySlice<FakeWebSocketRepository.Call> {
    webSocket.calls.dropFirst(cleared.withLock { $0.socket })
  }

  /// Every pack through `NaviaRepository` since the calls were last cleared.
  var repositoryPacks: [GroupFakeNavia.Pack] {
    naviaRepository.calls.dropFirst(cleared.withLock { $0.repository }).compactMap {
      if case .packRouted(let message, let sender, let recipient) = $0 {
        GroupFakeNavia.Pack(message: message, from: sender, to: recipient)
      } else {
        nil
      }
    }
  }

  /// The group DIDs of `groupId`'s current members, ours included.
  func memberDids(_ groupId: String) async throws -> Set<String> {
    Set(try await members.getMembersForGroupSnapshot(groupId: groupId).map(\.groupDid))
  }

  /// The warnings logged so far.
  var warnings: [String] { sink.messages(at: .warning) }
}

/// The inviter's keys every stored invite of the tests carries, which the accept starts its Olm
/// session from, and the JSON text the database holds them as.
let testInviterBundle = PeerBundle(
  ik: Data(repeating: 1, count: 32), otk: Data(repeating: 2, count: 32),
  kem: Data(repeating: 3, count: 1184), caps: 0)
let testInviterRk = testInviterBundle.encoded().serialized() ?? ""

/// A frame as the socket hands it to the inbound group handler: `id`, `type`, `from`, `to` when
/// given, and `body`. Navia unpacks a frame only for a sender it proved, so no frame says so.
func groupFrame(
  _ type: DIDCommType, id: String, from: String, to: [String]? = nil, body: JSONObject
) -> String {
  var frame = JSONObject()
  frame.put("id", id)
  frame.put("type", type.rawValue)
  frame.put("from", from)
  if let to { frame.put("to", JSONArray(to)) }
  var body = body
  // An invite carries the inviter's keys for the Olm session its accept starts
  if type == .groupInvite, body.optJSONObject("rk") == nil {
    body.put("rk", testInviterBundle.encoded())
  }
  frame.put("body", body)
  return frame.serialized() ?? ""
}

/// A JSON object of text members, in order.
func jsonObject(_ members: KeyValuePairs<String, String>) -> JSONObject {
  var object = JSONObject()
  for (name, value) in members { object.put(name, value) }
  return object
}

/// A roster body's `members`: one object per entry, `name` and `did`, and `"admin": true` on the
/// DID `admin` names.
func rosterMembers(_ entries: [(name: String, did: String)], admin: String? = nil) -> JSONArray {
  JSONArray(
    entries.map { entry -> JSONValue in
      var member = jsonObject(["name": entry.name, "did": entry.did])
      if entry.did == admin { member.put("admin", true) }
      return .object(member)
    })
}

/// A DIRECT conversation between our `ourDid` and `peerDid`, named after the peer.
func directConversation(
  _ id: String, ourDid: String, peerDid: String, peerName: String, ourName: String = "David"
) -> ConversationRecord {
  conversationRecord(
    id: id, type: .direct, name: peerName,
    participants: [
      participant(ourDid, ourName, isCurrentUser: true),
      participant(peerDid, peerName, isCurrentUser: false),
    ])
}

/// A pack's message read back as JSON.
func packedJSON(_ message: String) throws -> JSONObject {
  try JSONObject(parsing: message)
}

/// The texts of a JSON array.
func texts(_ array: JSONArray?) -> [String] {
  (array ?? JSONArray()).map { $0?.stringValue ?? "" }
}

/// The value of a successful result, Kotlin's `getOrThrow()`; a failed one fails the test.
func groupSuccess<Value>(
  _ result: AppResult<Value>, sourceLocation: SourceLocation = #_sourceLocation
) throws -> Value {
  switch result {
  case .success(let value): return value
  case .error(let error):
    throw TestFailure("expected a success, got \(error.kind.rawValue): \(error.message)")
  case .loading: throw TestFailure("expected a success, got loading")
  }
}

/// The error of a failed result, Kotlin's `exceptionOrNull()`; a successful one fails the test.
func groupFailure<Value>(_ result: AppResult<Value>) throws -> AppError {
  guard case .error(let error) = result else { throw TestFailure("expected a failure") }
  return error
}

/// Whether `result` is the failure a cancelled caller gets: its cause is the cancellation.
func isCancelled<Value>(_ result: AppResult<Value>) -> Bool {
  guard case .error(let error) = result else { return false }
  return error.cause is CancellationError
}

/// `body` run in a task that is already cancelled when it starts, as a caller whose scope was
/// cancelled calls in.
func inCancelledTask<Value: Sendable>(_ body: @escaping @Sendable () async -> Value) async -> Value
{
  await Task {
    withUnsafeCurrentTask { $0?.cancel() }
    return await body()
  }.value
}

/// Whether this device is back from an absence of its own.
final class FakeOwnAbsence: GroupCatchUpSchedule {
  private let state = OSAllocatedUnfairLock(initialState: false)
  private let woken = OSAllocatedUnfairLock(initialState: [Int64]())

  /// The times a frame queued for later was announced for.
  var wakes: [Int64] { woken.withLock { $0 } }

  func wakeAt(_ at: Int64) { woken.withLock { $0.append(at) } }

  var justBack: Bool {
    get { state.withLock { $0 } }
    set { state.withLock { $0 = newValue } }
  }

  func due() -> AsyncStream<Int64> { AsyncStream { $0.finish() } }

  func isJustBack() -> Bool { justBack }
}
