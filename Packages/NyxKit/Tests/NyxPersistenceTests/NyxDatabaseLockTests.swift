import Foundation
import GRDB
import NyxFoundation
import NyxTestSupport
import Testing

@testable import NyxPersistence

/// The lock and the unlock of `NyxDatabase`. The port of nyx-android's `SessionOpenHelperTest` and
/// `SessionOpenHelperRoomTest`, which pin that the helper holds the passphrase only while a
/// session is open, makes its delegate on first use, and at the lock ends every query and
/// observation, closes the delegate and zeroes the passphrase.
///
/// `SessionOpenHelperTest`'s cases are the handle's:
/// - refuse while the key gate is closed: `an open with the gate closed throws and makes nothing`;
/// - open on first use with the gate's passphrase and reuse it: `an open hands out one passphrase,
///   and opening again reuses the pool`;
/// - close the delegate and zero the passphrase at the lock: `the lock zeroes the passphrase it
///   was handed`;
/// - refuse after the lock, and open again with a fresh copy after the next PIN: `a locked database
///   refuses every access with closed` and `the next open hands out a fresh passphrase and finds
///   the data`;
/// - close twice or before any open does nothing: `locking twice, or before any open, does
///   nothing`;
/// - zero the copy and rethrow when the delegate cannot be made: `an open that fails leaves the
///   database closed, and the next one opens it`.
///
/// `SessionOpenHelperRoomTest`'s cases are the observations' and the transactions':
/// - a transaction refuses while locked: `a locked database refuses every access with closed`;
/// - a flow ended on lock completes quietly, also when a write is followed at once by the lock:
///   `the lock ends a live observation without an error` and `a write followed at once by the lock
///   ends the stream quietly`;
/// - a flow still fails for an error that is not the lock: `StoreObservationTests` (`the stream
///   ends with the error a read throws`);
/// - Room's own invalidation work never escapes as an uncaught exception: nothing runs once the
///   stream has ended (`the lock ends a live observation without an error`).
///
/// Not ported: the write-ahead logging choice carried to the delegate (`SessionOpenHelperTest`'s
/// WAL case), as the pool is always in WAL mode and the choice is not the caller's; the factory
/// (`the factory's lock closes the helper it made, and a replacement closes the one before`), as
/// `AppContainer` owns the one handle; and `a DAO works after the lock and the next PIN, and the
/// same Flow collector sees a write made after it`, as the stream ends at the lock, so a collector
/// resubscribes after the next PIN (`GlobalModalManager.sessionChanged`) instead of going on.
///
/// What iOS adds is what Room does for it: an observation that the lock ends without an error, and
/// a transaction that has `transactionWait` to end before the lock aborts it. The lock runs on the
/// database's clock, a `TestClock` here.
@Suite(.timeLimit(.minutes(2)))
struct NyxDatabaseLockTests {
  private let directory: TestDirectory
  private let provider = FakeDatabasePassphraseProvider(passphrase: testPassphrase)
  private let clock = TestClock()
  private let sink = RecordingLogSink()
  private let database: NyxDatabase

  init() throws {
    directory = try TestDirectory()
    database = NyxDatabase(
      passphraseProvider: provider, directory: directory.url,
      applySchema: { try AppDatabaseSchema.apply(to: $0) }, statementObserver: nil, clock: clock,
      log: sink.log(.persistence))
  }

  private var transaction: GRDBTransactionRunner { GRDBTransactionRunner(database: database) }

  private func conversations() async throws -> Int {
    try await database.read { db in try count(db, "conversations") }
  }

  private let wiped = [UInt8](repeating: 0, count: testPassphrase.count)

  // MARK: - Open

  @Test("a handle that was never opened touches no file and no key, and refuses with closed")
  func neverOpened() async throws {
    #expect(provider.handedOutCount == 0)
    #expect(!FileManager.default.fileExists(atPath: directory.url.path(percentEncoded: false)))

    await #expect(throws: NyxDatabaseError.closed) { try await conversations() }
  }

  @Test("an open hands out one passphrase, and opening again reuses the pool")
  func opensOnce() async throws {
    try await database.openForSession()
    try await database.write { db in try insertConversation(db, id: "conversation-1") }
    try await database.openForSession()

    #expect(provider.handedOutCount == 1)
    #expect(provider.handedOutBytes == [testPassphrase])
    #expect(try await conversations() == 1)
  }

  @Test("an open with the gate closed throws and makes nothing")
  func openWithTheGateClosed() async throws {
    provider.refuse(with: TestFailure("gate closed"))

    await #expect(throws: TestFailure("gate closed")) { try await database.openForSession() }

    #expect(provider.handedOutCount == 0)
    #expect(!FileManager.default.fileExists(atPath: directory.url.path(percentEncoded: false)))
    await #expect(throws: NyxDatabaseError.closed) { try await conversations() }
  }

  @Test("an open that fails leaves the database closed, and the next one opens it")
  func failedOpenThenOpen() async throws {
    // A file that is not a database, which the passphrase does not open
    try FileManager.default.createDirectory(at: directory.url, withIntermediateDirectories: true)
    try Data(repeating: 0x41, count: 4096).write(to: directory.databaseURL)

    await #expect(throws: (any Error).self) { try await database.openForSession() }
    await #expect(throws: NyxDatabaseError.closed) { try await conversations() }
    #expect(provider.handedOutBytes == [wiped], "the passphrase of the failed open is wiped")

    try FileManager.default.removeItem(at: directory.databaseURL)
    try await database.openForSession()

    #expect(try await conversations() == 0)
    #expect(provider.handedOutBytes == [wiped, testPassphrase])
  }

  // MARK: - Lock

  @Test("the lock zeroes the passphrase it was handed")
  func lockZeroesThePassphrase() async throws {
    try await database.openForSession()
    #expect(provider.handedOutBytes == [testPassphrase])

    await database.closeForLock()

    #expect(provider.handedOutBytes == [wiped])
  }

  @Test("the lock zeroes the passphrase when the pool does not close, and says so")
  func lockZeroesThePassphraseWhenThePoolWillNotClose() async throws {
    try await database.openForSession()
    // A statement kept past its use is never finalized, so SQLite refuses to close the connection
    let kept = KeptStatement()
    try await database.write { db in kept.hold(try db.makeStatement(sql: "SELECT 1")) }
    defer { kept.release() }

    await database.closeForLock()

    #expect(sink.messages(at: .warning).contains { $0.hasPrefix("Database pool not closed") })
    #expect(provider.handedOutBytes == [wiped])
    await #expect(throws: NyxDatabaseError.closed) { try await conversations() }
  }

  @Test(
    "a locked database refuses every access with closed, where Android's query fails with the gate's refusal"
  )
  func lockedRefusesEverything() async throws {
    try await database.openForSession()
    await database.closeForLock()

    await #expect(throws: NyxDatabaseError.closed) { try await conversations() }
    await #expect(throws: NyxDatabaseError.closed) {
      try await database.write { db in try insertConversation(db, id: "conversation-1") }
    }
    await #expect(throws: NyxDatabaseError.closed) { try await transaction { 1 } }
    #expect(try await collect(database.observe { db in try count(db, "conversations") }) == [])
  }

  @Test("the next open hands out a fresh passphrase and finds the data")
  func reopenFindsTheData() async throws {
    try await database.openForSession()
    try await database.write { db in try insertConversation(db, id: "conversation-1") }
    await database.closeForLock()

    try await database.openForSession()

    #expect(try await conversations() == 1)
    #expect(provider.handedOutBytes == [wiped, testPassphrase])
    // The handle is the same: a store made before the lock reads again
    let values = database.observe { db in try count(db, "conversations") }
    #expect(try await first(values) == 1)
  }

  @Test("locking twice, or before any open, does nothing")
  func lockTwice() async throws {
    await database.closeForLock()
    #expect(provider.handedOutCount == 0)

    try await database.openForSession()
    await database.closeForLock()
    await database.closeForLock()

    #expect(provider.handedOutBytes == [wiped])
    #expect(sink.messages(at: .warning) == [])
  }

  @Test("the lock ends a live observation without an error")
  func lockEndsObservations() async throws {
    try await database.openForSession()
    var values = database.observe { db in try count(db, "conversations") }.makeAsyncIterator()
    #expect(try await values.next() == 0)

    await database.closeForLock()

    // What is buffered is delivered, then the stream finishes: it does not throw
    while try await values.next() != nil {}
  }

  @Test("a write followed at once by the lock ends the stream quietly")
  func writeThenLock() async throws {
    try await database.openForSession()
    var values = database.observe { db in try count(db, "conversations") }.makeAsyncIterator()
    #expect(try await values.next() == 0)

    try await database.write { db in try insertConversation(db, id: "conversation-1") }
    await database.closeForLock()

    // Whatever the stream still holds comes first, then it finishes: it never throws
    while try await values.next() != nil {}
    #expect(sink.messages(at: .warning) == [])
  }

  @Test("a transaction that ends within the wait commits, and the lock is quiet")
  func transactionEndsInTime() async throws {
    try await database.openForSession()
    let inside = TestGate()
    let release = TestGate()
    let running = Task {
      try await transaction {
        try await database.write { db in try insertConversation(db, id: "conversation-1") }
        inside.open()
        try await release.wait()
      }
    }
    try await inside.wait()

    let locking = Task { await database.closeForLock() }
    #expect(await clock.waitForSleepers(1))
    release.open()
    await locking.value
    try await running.value

    #expect(clock.sleeperCount == 0)
    #expect(sink.messages(at: .warning) == [])
    try await database.openForSession()
    #expect(try await conversations() == 1)
  }

  @Test(
    "a transaction still open after 2 s on the clock is aborted, rolled back and the lock goes on")
  func transactionAbortedAfterTheWait() async throws {
    try await database.openForSession()
    let inside = TestGate()
    let release = TestGate()
    let running = Task {
      try await transaction {
        try await database.write { db in try insertConversation(db, id: "conversation-1") }
        inside.open()
        try await release.wait()
      }
    }
    try await inside.wait()

    let finished = StateValue(false)
    let locking = Task {
      await database.closeForLock()
      finished.value = true
    }
    #expect(await clock.waitForSleepers(1))

    // Short of the wait, the lock is still waiting for the transaction
    clock.advance(by: .milliseconds(1_999))
    for _ in 0..<50 { await Task.yield() }
    #expect(!finished.value)

    clock.advance(by: .milliseconds(1))
    await locking.value
    #expect(finished.value)
    #expect(provider.handedOutBytes == [wiped])
    #expect(sink.messages(at: .warning) == ["Aborting 1 transaction(s) still open at the lock"])

    // The block that was left running ends with the refusal, and nothing it wrote is kept
    release.open()
    await #expect(throws: NyxDatabaseError.closed) { try await running.value }
    try await database.openForSession()
    #expect(try await conversations() == 0)
  }

  @Test(
    "20 locks and unlocks, each with a live observation and a transaction open, leave nothing behind"
  )
  func twentyCycles() async throws {
    for cycle in 1...20 {
      try await database.openForSession()
      var values = database.observe { db in try count(db, "conversations") }.makeAsyncIterator()
      #expect(try await values.next() == cycle - 1, "cycle \(cycle)")

      let inside = TestGate()
      let release = TestGate()
      let running = Task {
        try await transaction {
          try await database.write { db in try insertConversation(db, id: "conversation-\(cycle)") }
          inside.open()
          try await release.wait()
        }
      }
      try await inside.wait()

      let locking = Task { await database.closeForLock() }
      #expect(await clock.waitForSleepers(1), "cycle \(cycle)")
      release.open()
      await locking.value
      try await running.value
      while try await values.next() != nil {}

      #expect(clock.sleeperCount == 0, "cycle \(cycle)")
    }

    // Every transaction committed, every passphrase was wiped, and no lock aborted anything
    try await database.openForSession()
    #expect(try await conversations() == 20)
    #expect(provider.handedOutBytes == [[UInt8]](repeating: wiped, count: 20) + [testPassphrase])
    #expect(sink.messages(at: .warning) == [])
  }
}

/// A statement a test keeps past the transaction that made it.
private final class KeptStatement: @unchecked Sendable {
  private let lock = NSLock()
  private var statement: Statement?

  func hold(_ statement: Statement) { lock.withLock { self.statement = statement } }

  func release() { lock.withLock { statement = nil } }
}
