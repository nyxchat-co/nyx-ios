import Foundation
import GRDB
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxNetwork
import NyxProtocol
import NyxTestSupport
import os

@testable import NyxData
@testable import NyxPersistence

// The message repository over a real database, as nyx-android's MessageRepositoryImpl tests run it
// over Room or over mocked DAOs. Where those tests verify a DAO call, these look at what the call
// left in the database; where they verify that a call never happened, at the writes a SQL trigger
// logs (`TestDatabase.logWrites()`); and where a mocked DAO throws, a trigger makes the statement
// fail (`TestDatabase.failWrites(_:on:when:message:)`).

extension TestDatabase {
  var messages: MessageStore { MessageStore(database: database) }
  var groupInvites: GroupInviteStore { GroupInviteStore(database: database) }
  var groupRosterOutbox: GroupRosterOutboxStore { GroupRosterOutboxStore(database: database) }
  var chatDeleteOutbox: ChatDeleteOutboxStore { ChatDeleteOutboxStore(database: database) }
  var calls: GRDBCallStore { GRDBCallStore(database: database) }

  /// Runs `sql`, one statement or more, on the writer.
  func execute(_ sql: String) async throws {
    try await database.write { db in try db.execute(sql: sql) }
  }

  /// Logs the writes the message tests look at into a table of their own, in the order they land,
  /// for `writes()`: each message inserted, deleted or moved to another status, each
  /// conversation's new timestamp, unread count change and delete, and each feature row deleted.
  func logWrites() async throws {
    try await execute(
      """
      CREATE TABLE test_writes(seq INTEGER PRIMARY KEY AUTOINCREMENT, entry TEXT NOT NULL);
      CREATE TRIGGER test_log_message_insert AFTER INSERT ON messages BEGIN
        INSERT INTO test_writes(entry) VALUES ('insert message ' || NEW.id);
      END;
      CREATE TRIGGER test_log_message_status AFTER UPDATE OF status ON messages BEGIN
        INSERT INTO test_writes(entry) VALUES ('status ' || NEW.id || ' ' || OLD.status || '>' || NEW.status);
      END;
      CREATE TRIGGER test_log_message_delete AFTER DELETE ON messages BEGIN
        INSERT INTO test_writes(entry) VALUES ('delete message ' || OLD.id);
      END;
      CREATE TRIGGER test_log_conversation_timestamp AFTER UPDATE OF timestamp ON conversations BEGIN
        INSERT INTO test_writes(entry) VALUES ('timestamp ' || NEW.id || ' ' || NEW.timestamp);
      END;
      CREATE TRIGGER test_log_conversation_unread AFTER UPDATE OF unread_count ON conversations BEGIN
        INSERT INTO test_writes(entry)
          VALUES ('unread ' || NEW.id || ' ' || OLD.unread_count || '>' || NEW.unread_count);
      END;
      CREATE TRIGGER test_log_conversation_delete AFTER DELETE ON conversations BEGIN
        INSERT INTO test_writes(entry) VALUES ('delete conversation ' || OLD.id);
      END;
      """)
  }

  /// What `logWrites()` logged so far, oldest first.
  func writes() async throws -> [String] {
    try await database.read { db in
      try String.fetchAll(db, sql: "SELECT entry FROM test_writes ORDER BY seq")
    }
  }

  /// Makes each statement that does `event` (`DELETE`, `INSERT` or `UPDATE OF <column>`) on
  /// `table` to a row matching `condition` fail with `message`, rolling back the transaction it is
  /// part of, as a mocked DAO that throws makes Room roll back. The trigger is named `name`.
  func failWrites(
    _ name: String, on table: String, event: String, when condition: String = "1",
    message: String
  ) async throws {
    try await execute(
      """
      CREATE TRIGGER test_fail_\(name) BEFORE \(event) ON \(table) WHEN \(condition) BEGIN
        SELECT RAISE(ABORT, '\(message)');
      END;
      """)
  }

  /// Drops the trigger `failWrites` made under `name`.
  func stopFailing(_ name: String) async throws {
    try await execute("DROP TRIGGER test_fail_\(name)")
  }

  /// Runs `action` on the writer once, right after the first transaction that changes `table`
  /// commits, before the write that committed it hands back: a cancellation that lands once a
  /// write has reached the database.
  func onceCommitted(changing table: String, _ action: @escaping @Sendable () -> Void)
    async throws
  {
    try await database.write { db in
      db.add(
        transactionObserver: CommitObserver(table: table, action: action),
        extent: .databaseLifetime)
    }
  }

  /// The status of the message `messageId` as stored, or nil when it is gone.
  func status(of messageId: String) async throws -> String? {
    try await messages.getMessageById(messageId)?.status
  }

  /// The status of each recipient row of `messageId`, by recipient.
  func recipientStatuses(_ messageId: String) async throws -> [String: String] {
    Dictionary(
      try await messages.getRecipients(messageId).map { ($0.recipientDid, $0.status) },
      uniquingKeysWith: { first, _ in first })
  }

  /// Stores `message` as it is, the way a DAO insert in the Android tests does.
  func store(_ message: Message) async throws {
    try await messages.insertMessage(MessageMapper.toEntity(message))
  }
}

/// The observer of `TestDatabase.onceCommitted(changing:_:)`, which only ever runs on the writer.
private final class CommitObserver: TransactionObserver {
  private let table: String
  private let action: @Sendable () -> Void
  private var changed = false
  private var done = false

  init(table: String, action: @escaping @Sendable () -> Void) {
    self.table = table
    self.action = action
  }

  func observes(eventsOfKind eventKind: DatabaseEventKind) -> Bool {
    !done && eventKind.tableName == table
  }

  func databaseDidChange(with event: DatabaseEvent) {
    changed = true
  }

  func databaseDidCommit(_ db: Database) {
    guard changed, !done else { return }
    done = true
    action()
  }

  func databaseDidRollback(_ db: Database) {
    changed = false
  }
}

/// A message of `conversationId` from `senderId`.
func message(
  _ id: String, in conversationId: String, from senderId: String, content: String = "zdravo",
  at timestamp: Int64 = 1_000, status: MessageStatus = .sending
) -> Message {
  Message(
    id: id, conversationId: conversationId, senderId: senderId, content: content,
    timestamp: timestamp, status: status, type: .text)
}

extension Message {
  /// The message with `status`: Kotlin's `copy(status = ...)`.
  func withStatus(_ status: MessageStatus) -> Message {
    var copy = self
    copy.status = status
    return copy
  }
}

/// Navia as the message tests see it: the packs of `NaviaManager` and its store, and the pack of
/// the control plane (`MediatorFramePacking`), as nyx-android's tests stub `NaviaManager`.
///
/// Every pack is recorded, and answered by the closure given to `answer(_:)`, "packed" until
/// then; a chat message's pack can be held at a gate (`hold(_:at:)`), as a slow FFI call.
final class FakeMessageNavia: MessageNavia, MediatorFramePacking {
  /// Which pack a call went through.
  enum Mode: Sendable, Equatable {
    /// `packRouted(_:from:to:)`, which opens Navia when it is closed.
    case lazy

    /// `packRoutedIfOpen(_:from:to:)`.
    case ifOpen

    /// The control plane's pack: a hint.
    case control
  }

  /// One pack.
  struct Pack: Sendable, Equatable {
    let plaintext: String
    let from: String
    let to: String
    let mode: Mode

    /// The plaintext as a JSON object, empty when it is not one.
    var envelope: JSONObject { (try? JSONObject(parsing: plaintext)) ?? JSONObject() }

    /// The plaintext's `id`.
    var id: String { envelope.optString("id") }

    /// The plaintext's `body`, when it is a string.
    var body: String { envelope.optString("body") }

    /// The plaintext's `type`.
    var type: String { envelope.optString("type") }
  }

  /// One write to the Navia store.
  struct Insert: Sendable, Equatable {
    let category: String
    let key: String
    let value: String
  }

  typealias Answer = @Sendable (Pack) async throws -> String

  private struct State: Sendable {
    var packs: [Pack] = []
    var inserts: [Insert] = []
    var answer: Answer = { _ in "packed" }
    var insertAnswer: @Sendable (Insert) async throws -> Void = { _ in }
    var holds: [String: TestGate] = [:]
    var noSession: Set<String> = []
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  /// Every pack so far, in order, whatever its mode.
  var packs: [Pack] { state.withLock { $0.packs } }

  /// The chat packs so far, `packRouted(_:from:to:)`, in order.
  var chatPacks: [Pack] { packs.filter { $0.mode == .lazy } }

  /// The receipt packs so far, `packRoutedIfOpen(_:from:to:)`, in order.
  var receiptPacks: [Pack] { packs.filter { $0.mode == .ifOpen } }

  /// Every write to the Navia store so far, in order.
  var inserts: [Insert] { state.withLock { $0.inserts } }

  /// The pairs (`"from>to"`) that wait for an Olm session: `awaitsRatchetSession(from:to:)` says
  /// so for them, and a chat pack from one throws `RatchetNoSessionError`.
  func setAwaitingSession(from: String, to: String, _ waiting: Bool = true) {
    state.withLock {
      if waiting {
        $0.noSession.insert("\(from)>\(to)")
      } else {
        $0.noSession.remove("\(from)>\(to)")
      }
    }
  }

  func awaitsRatchetSession(from: String, to: String) async throws -> Bool {
    state.withLock { $0.noSession.contains("\(from)>\(to)") }
  }

  /// Answers every pack from now on with `answer`.
  func answer(_ answer: @escaping Answer) {
    state.withLock { $0.answer = answer }
  }

  /// Answers every write to the Navia store from now on with `answer`.
  func answerInsert(_ answer: @escaping @Sendable (Insert) async throws -> Void) {
    state.withLock { $0.insertAnswer = answer }
  }

  /// Holds each chat pack of the message `messageId` at `gate` until the test opens it.
  func hold(_ messageId: String, at gate: TestGate) {
    state.withLock { $0.holds[messageId] = gate }
  }

  func packRouted(_ message: String, from: String, to: String) async throws -> RoutedFrame {
    let frame = try await answering(Pack(plaintext: message, from: from, to: to, mode: .lazy))
    return RoutedFrame(
      frame: frame, ackId: Self.ackID(of: frame),
      payRequired: [PayMark(did: to, kind: .in)], payOptional: [PayMark(did: from, kind: .in)])
  }

  func packRoutedIfOpen(_ message: String, from: String, to: String) async throws -> RoutedFrame {
    let frame = try await answering(Pack(plaintext: message, from: from, to: to, mode: .ifOpen))
    return RoutedFrame(
      frame: frame, ackId: Self.ackID(of: frame),
      payRequired: [PayMark(did: to, kind: .in)], payOptional: [PayMark(did: from, kind: .in)])
  }

  /// The forward id a packed `frame` carries: the mediator's ACK of it names this.
  static func ackID(of frame: String) -> String { "ack-of:\(frame)" }

  func insert(category: String, key: String, value: String) async throws {
    let insert = Insert(category: category, key: key, value: value)
    let answer = state.withLock { state in
      state.inserts.append(insert)
      return state.insertAnswer
    }
    try await answer(insert)
  }

  func packDirect(_ plaintext: String, from: String, to: String, openNavia: Bool) async throws
    -> MediatorPack
  {
    .packed(try await answering(Pack(plaintext: plaintext, from: from, to: to, mode: .control)))
  }

  private func answering(_ pack: Pack) async throws -> String {
    let (answer, gate, noSession) = state.withLock { state in
      state.packs.append(pack)
      return (
        state.answer, pack.mode == .lazy ? state.holds[pack.id] : nil,
        pack.mode != .control && state.noSession.contains("\(pack.from)>\(pack.to)")
      )
    }
    if noSession { throw RatchetNoSessionError() }
    if let gate { try await gate.wait() }
    return try await answer(pack)
  }
}

/// `GRDBTransactionRunner` that counts the transactions it opens and the ones open now, and records
/// each commit in `steps`: the counting runner of nyx-android's conversation tests.
final class RecordingTransactionRunner: DatabaseTransactionRunner {
  private let inner: GRDBTransactionRunner
  private let state = OSAllocatedUnfairLock(initialState: (opened: 0, depth: 0))

  /// Where each commit is recorded, as "committed", in order with the other fakes' events.
  let steps: Timeline

  init(database: NyxDatabase, steps: Timeline) {
    inner = GRDBTransactionRunner(database: database)
    self.steps = steps
  }

  /// How many transactions were opened.
  var opened: Int { state.withLock { $0.opened } }

  /// How many transactions are open now.
  var depth: Int { state.withLock { $0.depth } }

  func run<R>(isolation: isolated (any Actor)?, _ block: () async throws -> R) async throws -> R {
    state.withLock { state in
      state.opened += 1
      state.depth += 1
    }
    defer { state.withLock { $0.depth -= 1 } }
    let result = try await inner.run(isolation: isolation, block)
    steps.record("committed")
    return result
  }
}

/// The message repository over a database of its own, with every port it takes faked: Navia, the
/// socket, the group repository, the advertise writer and the attachment seam.
///
/// The socket is authenticated, and its connection has no session until `connect(_:)`. Recipient
/// rows are stamped from `wallClock`.
final class MessageHarness: Sendable {
  /// The DID this device speaks as on the mediator connection: the `from` of every hint.
  static let socketDid = "did:peer:2.EzSocketDid"

  /// The mediator's DID: the `to` of every hint.
  static let mediatorDid = "did:peer:2.EzMediatorDid"

  /// The session nonce of `connect(_:)`.
  static let nonce = "nxOV5L-Q5IU1RQVVwZqaVg"

  let db: TestDatabase
  let navia = FakeMessageNavia()
  let socket: FakeWebSocketRepository
  let groups = FakeGroupRepository()
  let advertiser = FakeMediatorAdvertising()
  let whistleWire = FakeWhistleWire()
  let attachments = FakeOutgoingAttachments()
  let mediatorDids = FakeMediatorDidRepository(did: MessageHarness.socketDid)
  let correlator = ControlCorrelator()
  let wallClock: ManualClock

  /// The repository's clock: `wallClock`'s time, with a hook on each read of the wall clock.
  let clock: HookedWallClock
  let logSink = RecordingLogSink()
  let steps = Timeline()
  let transaction: RecordingTransactionRunner
  let repository: MessageRepositoryImpl
  let funding = FakePayFunding()
  let mailboxCloser = FakeMailboxCloser()
  let notices = PreferencesPaymentNotices(preferences: InMemoryAutoDownloadPreferences())

  init(
    connected: Bool = true, wallMillis: Int64 = 1_700_000_000_000, database: TestDatabase? = nil
  ) throws {
    db = try database ?? TestDatabase()
    socket = FakeWebSocketRepository(connected: connected)
    wallClock = ManualClock(wallMillis: wallMillis)
    clock = HookedWallClock(wallClock)
    transaction = RecordingTransactionRunner(database: db.database, steps: steps)
    repository = MessageRepositoryImpl(
      messageStore: db.messages, conversationStore: db.conversations,
      groupMemberStore: db.groupMembers, groupInviteStore: db.groupInvites,
      groupRosterOutboxStore: db.groupRosterOutbox,
      chatDeleteOutboxStore: db.chatDeleteOutbox, contactStore: db.contacts,
      callStore: db.calls, navia: navia,
      webSocketRepository: socket,
      groupRepository: groups, transaction: transaction,
      mediatorAuthAdvertiser: advertiser, whistleWire: whistleWire,
      outgoingAttachments: attachments, payFunding: funding, mailboxCloser: mailboxCloser,
      paymentNotices: notices, devices: db.devices,
      clock: clock, log: logSink.log(.chat))
  }

  /// Authenticates the connection with a session that lists `features`.
  func connect(_ features: MediatorFeature...) {
    correlator.onAuthenticated(
      connectionID: 1, session: MediatorSession(nonce: Self.nonce, features: Set(features)))
  }

  /// What the whistle links were asked to send for a message, as the packs they would make.
  var whistleChatSends: [FakeMessageNavia.Pack] {
    whistleWire.sent.filter(\.openNavia).map {
      FakeMessageNavia.Pack(plaintext: $0.envelope, from: $0.whistleDid, to: $0.to, mode: .lazy)
    }
  }

  /// What the whistle links were asked to send for a receipt or another frame that opens nothing.
  var whistleReceiptSends: [FakeMessageNavia.Pack] {
    whistleWire.sent.filter { !$0.openNavia }.map {
      FakeMessageNavia.Pack(plaintext: $0.envelope, from: $0.whistleDid, to: $0.to, mode: .ifOpen)
    }
  }

  /// The frames written one at a time, confirmed or not, in order.
  var sentMessages: [String] {
    socket.calls.compactMap { call in
      switch call {
      case .sendRouted(let frame), .sendRoutedUnconfirmed(let frame): return frame.frame
      default: return nil
      }
    }
  }

  /// The timeouts of each wait for an authenticated socket, in order.
  var connectionWaits: [Int64] {
    socket.calls.compactMap { call in
      if case .awaitConnected(let timeoutMs) = call { return timeoutMs }
      return nil
    }
  }
}

/// `ManualClock`'s time, with a hook that each read of the wall clock runs first: a seam between
/// two steps of a repository method that reads the time between them.
final class HookedWallClock: NyxClock {
  private let base: ManualClock
  private let hook = OSAllocatedUnfairLock<(@Sendable () -> Void)?>(initialState: nil)

  init(_ base: ManualClock) {
    self.base = base
  }

  var monotonicNow: ContinuousClock.Instant { base.monotonicNow }

  var wallNow: Date {
    hook.withLock { $0 }?()
    return base.wallNow
  }

  /// Runs `action` on each read of the wall clock from now on; nil stops it.
  func onWallRead(_ action: (@Sendable () -> Void)?) {
    hook.withLock { $0 = action }
  }
}

/// The milliseconds since 1970 of this instant: Java's `System.currentTimeMillis()`.
func currentTimeMillis() -> Int64 {
  Int64(Date().timeIntervalSince1970 * 1_000)
}

/// Runs `body` in a task of its own and hands back how it ended, so a test can cancel that task
/// from inside a fake and go on reading the database on its own task.
func outcome<T: Sendable>(_ body: @escaping @Sendable () async throws -> T) async -> Result<
  T, any Error
> {
  await Task { try await body() }.result
}

/// Cancels the task that runs the caller, as a cancellation that lands on it from outside.
func cancelCurrentTask() {
  withUnsafeCurrentTask { $0?.cancel() }
}
