import GRDB
import NyxTestSupport
import Testing

@testable import NyxPersistence

/// `StoreObservation`, the stream behind every observing store method: Room's `Flow` of a DAO
/// query on GRDB's `ValueObservation`.
@Suite(.timeLimit(.minutes(1)))
struct StoreObservationTests {
  struct Failure: Error, Equatable {}

  /// An object a stream's read holds, which a test holds only weakly: it goes once nothing holds
  /// the read, which is once the observation is cancelled and GRDB has let go of it.
  final class Sentinel: Sendable {}

  private let storage: StoreDatabase

  init() throws {
    storage = try StoreDatabase()
  }

  private func conversationCount() -> AsyncThrowingStream<Int, any Error> {
    storage.database.observe { db in try count(db, "conversations") }
  }

  /// The conversation count, read by a `fetch` that holds `sentinel` and opens `ran` each time it
  /// runs.
  private func conversationCount(holding sentinel: Sentinel, ran: TestGate? = nil)
    -> AsyncThrowingStream<Int, any Error>
  {
    storage.database.observe { db in
      withExtendedLifetime(sentinel) {}
      ran?.open()
      return try count(db, "conversations")
    }
  }

  @Test("a stream gives the value at the start, then again after each change it read")
  func emitsAtStartAndAfterChanges() async throws {
    var iterator = conversationCount().makeAsyncIterator()
    #expect(try await iterator.next() == 0)

    try await storage.database.write { db in try insertConversation(db, id: "conversation-1") }
    #expect(try await next(&iterator) { $0 == 1 } == 1)

    try await storage.database.write { db in try insertConversation(db, id: "conversation-2") }
    #expect(try await next(&iterator) { $0 == 2 } == 2)
  }

  @Test("a stream never sees the writes of a transaction that rolls back")
  func rolledBackWriteEmitsNothing() async throws {
    var iterator = conversationCount().makeAsyncIterator()
    #expect(try await iterator.next() == 0)

    let transaction = GRDBTransactionRunner(database: storage.database)
    await #expect(throws: Failure()) {
      try await transaction {
        try await storage.database.write { db in
          try insertConversation(db, id: "conversation-1")
          try insertConversation(db, id: "conversation-3")
        }
        throw Failure()
      }
    }
    try await storage.database.write { db in try insertConversation(db, id: "conversation-2") }

    // The first value after the start is the one committed row, never the two rolled back
    #expect(try await next(&iterator) { $0 != 0 } == 1)
  }

  @Test("each call is a stream of its own, with its own reader")
  func eachCallIsItsOwnStream() async throws {
    let first = conversationCount()
    let second = conversationCount()
    try await storage.database.write { db in try insertConversation(db, id: "conversation-1") }

    var firstIterator = first.makeAsyncIterator()
    var secondIterator = second.makeAsyncIterator()
    #expect(try await next(&firstIterator) { $0 == 1 } == 1)
    #expect(try await next(&secondIterator) { $0 == 1 } == 1)
  }

  @Test("the stream ends with the error a read throws")
  func endsWithTheReadError() async throws {
    let stream: AsyncThrowingStream<Int, any Error> = storage.database.observe { db in
      try Int.fetchOne(db, sql: "SELECT COUNT(*) FROM no_such_table") ?? 0
    }

    let error = await thrownError { _ = try await collect(stream) }

    #expect(error is DatabaseError)
  }

  @Test("cancelling the reader's task ends the stream and its observation")
  func cancellingTheReaderEndsTheStream() async throws {
    weak var weakSentinel: Sentinel?
    let started = TestGate()
    let reader: Task<Int, any Error>
    do {
      let sentinel = Sentinel()
      weakSentinel = sentinel
      let stream = conversationCount(holding: sentinel)
      reader = Task {
        var values = 0
        for try await _ in stream {
          values += 1
          started.open()
        }
        return values
      }
    }
    try await started.wait()

    reader.cancel()

    #expect(try await reader.value >= 1)
    try await storage.database.write { db in try insertConversation(db, id: "conversation-1") }
    #expect(await waitUntil { weakSentinel == nil })
  }

  @Test("a stream released unread cancels its observation, which lets go of its read")
  func releasingAnUnreadStreamEndsTheObservation() async throws {
    weak var weakSentinel: Sentinel?
    do {
      let ran = TestGate()
      let stream: AsyncThrowingStream<Int, any Error>
      do {
        let sentinel = Sentinel()
        weakSentinel = sentinel
        stream = conversationCount(holding: sentinel, ran: ran)
      }
      try await ran.wait()
      try await storage.database.write { _ in }

      // While the stream is kept, its observation holds the read, the one thing holding the
      // sentinel
      #expect(weakSentinel != nil)
      withExtendedLifetime(stream) {}
    }
    // GRDB stops a cancelled observation on the writer, so a write is a barrier to it
    try await storage.database.write { db in try insertConversation(db, id: "conversation-1") }

    #expect(await waitUntil { weakSentinel == nil })
  }

  @Test("a reader that stops iterating ends the observation, which lets go of its read")
  func stoppingIterationEndsTheObservation() async throws {
    weak var weakSentinel: Sentinel?
    do {
      let sentinel = Sentinel()
      weakSentinel = sentinel
      for try await value in conversationCount(holding: sentinel) {
        #expect(value == 0)
        break
      }
    }
    try await storage.database.write { db in try insertConversation(db, id: "conversation-1") }

    #expect(await waitUntil { weakSentinel == nil })
  }

  @Test("closing the database with a stream open does not fail, and the reader can still stop")
  func closingWithAnOpenStream() async throws {
    let started = TestGate()
    let reader = Task {
      for try await _ in conversationCount() { started.open() }
    }
    try await started.wait()

    try storage.database.close()
    reader.cancel()

    _ = try? await reader.value
  }
}
