import Foundation
import GRDB
import Testing

@testable import NyxPersistence

/// `GRDBTransactionRunner` keeps Room's `withTransaction` semantics on SQLCipher's
/// `SQLiteSession`: one transaction for the block and everything it runs, nested runners and
/// writes joining it, and a failed nested transaction rolling all of it back.
@Suite(.timeLimit(.minutes(1)))
struct TransactionRunnerTests {
  struct Failure: Error, Equatable {}

  private let directory: TestDirectory
  private let database: NyxDatabase
  private let transaction: GRDBTransactionRunner

  init() throws {
    directory = try TestDirectory()
    database = try openDatabase(in: directory)
    transaction = GRDBTransactionRunner(database: database)
  }

  private func conversations() async throws -> Int {
    try await database.read { db in try count(db, "conversations") }
  }

  @Test("everything the block writes commits together when it returns, with its result")
  func commits() async throws {
    let result = try await transaction {
      try await database.write { db in try insertConversation(db, id: "conversation-1") }
      try await database.write { db in
        try insertMessage(db, id: "message-1", conversationId: "conversation-1")
      }
      return "stored"
    }

    #expect(result == "stored")
    #expect(try await conversations() == 1)
    #expect(try await database.read { db in try count(db, "messages") } == 1)
  }

  @Test("nothing commits when the block throws, the error is rethrown, and the writer is free")
  func rollsBackOnThrow() async throws {
    await #expect(throws: Failure()) {
      try await transaction {
        try await database.write { db in try insertConversation(db, id: "conversation-1") }
        #expect(try await conversations() == 1)
        throw Failure()
      }
    }

    #expect(try await conversations() == 0)
    try await database.write { db in try insertConversation(db, id: "conversation-2") }
    #expect(try await conversations() == 1)
  }

  @Test("reads in the block see its writes; reads outside it see none before it commits")
  func readsInsideAndOutside() async throws {
    try await transaction {
      try await database.write { db in try insertConversation(db, id: "conversation-1") }
      let outside = try await Task.detached { [database] in
        try await database.read { db in try count(db, "conversations") }
      }.value

      #expect(try await conversations() == 1)
      #expect(outside == 0)
    }

    #expect(try await conversations() == 1)
  }

  @Test("the child tasks of the block run in its transaction")
  func childTasksJoin() async throws {
    await #expect(throws: Failure()) {
      try await transaction {
        try await withThrowingTaskGroup(of: Void.self) { group in
          for index in 0..<3 {
            group.addTask { [database] in
              try await database.write { db in
                try insertConversation(db, id: "conversation-\(index)")
              }
            }
          }
          try await group.waitForAll()
        }
        #expect(try await conversations() == 3)
        throw Failure()
      }
    }

    #expect(try await conversations() == 0)
  }

  @Test("a runner called from the block joins its transaction instead of committing on its own")
  func nestedRunnerJoins() async throws {
    await #expect(throws: Failure()) {
      try await transaction {
        try await transaction {
          try await database.write { db in try insertConversation(db, id: "conversation-1") }
        }
        let outside = try await Task.detached { [database] in
          try await database.read { db in try count(db, "conversations") }
        }.value
        #expect(outside == 0)
        throw Failure()
      }
    }
    #expect(try await conversations() == 0)

    try await transaction {
      try await database.write { db in try insertConversation(db, id: "conversation-1") }
      try await transaction {
        try await database.write { db in try insertConversation(db, id: "conversation-2") }
      }
    }
    #expect(try await conversations() == 2)
  }

  @Test("a nested block that throws rolls the whole transaction back, even when it is caught")
  func failedNestedBlockRollsBack() async throws {
    let result = try await transaction {
      try await database.write { db in try insertConversation(db, id: "conversation-1") }
      do {
        try await transaction {
          try await database.write { db in try insertConversation(db, id: "conversation-2") }
          throw Failure()
        }
      } catch {
        #expect(error as? Failure == Failure())
      }
      try await database.write { db in try insertConversation(db, id: "conversation-3") }
      return 7
    }

    #expect(result == 7)
    #expect(try await conversations() == 0)
  }

  @Test("a write that throws in the block rolls the whole transaction back, even when caught")
  func failedWriteRollsBack() async throws {
    try await transaction {
      try await database.write { db in try insertConversation(db, id: "conversation-1") }
      await #expect(throws: DatabaseError.self) {
        try await database.write { db in try insertConversation(db, id: "conversation-1") }
      }
    }

    #expect(try await conversations() == 0)
  }

  @Test("a read that throws in the block does not roll it back")
  func failedReadKeepsTransaction() async throws {
    try await transaction {
      try await database.write { db in try insertConversation(db, id: "conversation-1") }
      await #expect(throws: DatabaseError.self) {
        try await database.read { db in try count(db, "no_such_table") }
      }
    }

    #expect(try await conversations() == 1)
  }

  @Test("the block runs in the caller's isolation")
  func keepsIsolation() async throws {
    let recorder = Recorder()

    try await recorder.store(in: transaction, database: database)

    #expect(await recorder.events == ["before", "after"])
    #expect(try await conversations() == 1)
  }

  @Test("a read sent to the transaction after it ended is refused")
  func lateWorkRefused() async throws {
    let (gate, open) = AsyncStream<Void>.makeStream()
    let late = try await transaction {
      // An unstructured task takes the transaction along, and outlives it here
      Task { [database] in
        for await _ in gate { break }
        return try await database.read { db in try count(db, "conversations") }
      }
    }
    open.yield()
    open.finish()

    await #expect(throws: NyxDatabaseError.transactionEnded) { try await late.value }
  }

  @Test("a write from outside the block waits for its transaction to end")
  func outsideWriteWaits() async throws {
    let outside = try await transaction {
      try await database.write { db in try insertConversation(db, id: "conversation-1") }
      let outside = Task.detached { [database] in
        try await database.write { db in try insertConversation(db, id: "conversation-2") }
      }
      #expect(try await conversations() == 1)
      return outside
    }

    try await outside.value
    #expect(try await conversations() == 2)
  }

  @Test("a runner of another database runs a transaction of its own")
  func otherDatabaseDoesNotJoin() async throws {
    let otherDirectory = try TestDirectory()
    let other = try openDatabase(in: otherDirectory)
    defer { try? other.close() }
    let otherTransaction = GRDBTransactionRunner(database: other)

    await #expect(throws: Failure()) {
      try await transaction {
        try await database.write { db in try insertConversation(db, id: "conversation-1") }
        try await otherTransaction {
          try await other.write { db in try insertConversation(db, id: "conversation-1") }
        }
        throw Failure()
      }
    }

    #expect(try await conversations() == 0)
    #expect(try await other.read { db in try count(db, "conversations") } == 1)
  }
}

/// Runs a transaction from an actor, whose state the block changes without a hop.
private actor Recorder {
  private(set) var events: [String] = []

  func store(in transaction: GRDBTransactionRunner, database: NyxDatabase) async throws {
    try await transaction {
      events.append("before")
      try await database.write { db in try insertConversation(db, id: "conversation-1") }
      events.append("after")
    }
  }
}
