import Foundation
import GRDB
import NyxFoundation
import NyxTestSupport
import Testing
import os

@testable import NyxPersistence

/// Every connection of the database is open when `open` returns, and none opens later, so the
/// database keeps working while its `completeUnlessOpen` files cannot be opened, as while the
/// device is locked.
///
/// The simulator has no data protection, so a test takes every permission off the files instead
/// (`LockedFiles`): as on a locked device, a new `open(2)` of one fails and a descriptor already
/// open keeps working.
@Suite(.timeLimit(.minutes(1)))
struct ReaderConnectionsTests {
  @Test("the pool has at most readerCount readers, and keeps them open")
  func configuration() {
    let passphrase = DatabasePassphrase(taking: SecretBytes(copying: testPassphrase))
    defer { passphrase.wipe() }

    let configuration = NyxDatabase.configuration(passphrase)

    #expect(configuration.maximumReaderCount == NyxDatabase.readerCount)
    #expect(configuration.persistentReadOnlyConnections)
  }

  @Test("every connection cuts the write-ahead log back to the size limit")
  func journalSizeLimit() async throws {
    let directory = try TestDirectory()
    let database = try openDatabase(in: directory)
    defer { try? database.close() }

    let limit = try await database.read { db in
      try Int.fetchOne(db, sql: "PRAGMA journal_size_limit")
    }

    #expect(limit == NyxDatabase.journalSizeLimit)
  }

  @Test("every connection zeroes deleted rows in their pages")
  func secureDelete() async throws {
    let directory = try TestDirectory()
    let database = try openDatabase(in: directory)
    defer { try? database.close() }

    let reader = try await database.read { db in try Int.fetchOne(db, sql: "PRAGMA secure_delete") }
    let writer = try await database.write { db in try Int.fetchOne(db, sql: "PRAGMA secure_delete")
    }

    #expect(reader == 1)
    #expect(writer == 1)
  }

  @Test("compacting tries the checkpoint again while a reader holds it off, then gives up")
  func checkpointRetriesWhenBusy() async throws {
    let attempts = OSAllocatedUnfairLock(initialState: 0)
    let busy = DatabaseError(resultCode: .SQLITE_BUSY)

    try await NyxDatabase.compact(
      vacuum: {},
      checkpoint: {
        let attempt = attempts.withLock { count -> Int in
          count += 1
          return count
        }
        if attempt < 3 { throw busy }
      })
    #expect(attempts.withLock { $0 } == 3)

    attempts.withLock { $0 = 0 }
    let error = await #expect(throws: DatabaseError.self) {
      try await NyxDatabase.compact(
        vacuum: {},
        checkpoint: {
          attempts.withLock { $0 += 1 }
          throw busy
        })
    }
    #expect(error?.resultCode == .SQLITE_BUSY)
    #expect(attempts.withLock { $0 } == NyxDatabase.checkpointAttempts)
  }

  @Test("compacting checkpoints even when the vacuum throws, and throws the vacuum's error")
  func checkpointRunsAfterFailedVacuum() async throws {
    struct VacuumFailed: Error {}
    let checkpoints = OSAllocatedUnfairLock(initialState: 0)

    await #expect(throws: VacuumFailed.self) {
      try await NyxDatabase.compact(
        vacuum: { throw VacuumFailed() }, checkpoint: { checkpoints.withLock { $0 += 1 } })
    }

    #expect(checkpoints.withLock { $0 } == 1)
  }

  @Test("reads and writes go on once no file of the database can be opened")
  func noConnectionOpensAfterOpen() async throws {
    let directory = try TestDirectory()
    let database = try openDatabase(in: directory)
    defer { try? database.close() }
    try await database.write { db in try insertConversation(db, id: "conversation-1") }

    let locked = try LockedFiles(of: directory)
    defer { locked.unlock() }
    // A connection opened now fails, as on a locked device
    let error = #expect(throws: DatabaseError.self) { try plainKeyedQueue(at: directory) }
    #expect(error?.resultCode == .SQLITE_CANTOPEN)

    let counts = try await overlappingReads(NyxDatabase.readerCount, of: database)
    // Reads beyond the readers wait for one instead of opening another
    let more = try await withThrowingTaskGroup(of: Int.self) { group in
      for _ in 0..<(2 * NyxDatabase.readerCount) {
        group.addTask { try await database.read { db in try count(db, "conversations") } }
      }
      return try await group.reduce(into: []) { $0.append($1) }
    }
    try await database.write { db in try insertConversation(db, id: "conversation-2") }

    #expect(counts == Array(repeating: 1, count: NyxDatabase.readerCount))
    #expect(more == Array(repeating: 1, count: 2 * NyxDatabase.readerCount))
    #expect(try await database.read { db in try count(db, "conversations") } == 2)
  }

  @Test("openReaders opens the readers it is asked for, and the pool reuses them")
  func readersOpened() async throws {
    let directory = try TestDirectory()
    try openDatabase(in: directory).close()
    let pool = try keyedPool(at: directory)
    defer { try? pool.close() }

    try NyxDatabase.openReaders(of: pool, count: 2)
    let locked = try LockedFiles(of: directory)
    defer { locked.unlock() }

    let counts = try await withThrowingTaskGroup(of: Int.self) { group in
      let rendezvous = Rendezvous(count: 2)
      for _ in 0..<2 {
        group.addTask {
          try await pool.read { db in
            try rendezvous.arriveAndWait()
            return try count(db, "conversations")
          }
        }
      }
      return try await group.reduce(into: []) { $0.append($1) }
    }

    #expect(counts == [0, 0])
  }

  @Test("a reader that cannot open ends openReaders, which frees the readers it held")
  func readerFailure() throws {
    let directory = try TestDirectory()
    try openDatabase(in: directory).close()
    let pool = try keyedPool(at: directory)
    defer { try? pool.close() }
    try NyxDatabase.openReaders(of: pool, count: 2)
    let locked = try LockedFiles(of: directory)
    defer { locked.unlock() }

    // The two open readers wait for the others, which cannot open: the failure ends the wait
    let error = #expect(throws: DatabaseError.self) {
      try NyxDatabase.openReaders(of: pool, count: NyxDatabase.readerCount)
    }

    #expect(error?.resultCode == .SQLITE_CANTOPEN)
    #expect(try pool.read { db in try count(db, "conversations") } == 0)
  }
}

/// The database files in a test's directory with every permission taken off, as a locked device
/// takes the key of a `completeUnlessOpen` file: no new `open(2)` of one succeeds, while what is
/// open keeps working. `unlock()` gives the permissions back.
private struct LockedFiles {
  private let permissions: [String: Any]

  init(of directory: TestDirectory) throws {
    let fileManager = FileManager.default
    var permissions: [String: Any] = [:]
    for suffix in ["", "-wal", "-shm"] {
      let path = directory.databaseURL.path(percentEncoded: false) + suffix
      permissions[path] = try fileManager.attributesOfItem(atPath: path)[.posixPermissions]
      try fileManager.setAttributes([.posixPermissions: 0], ofItemAtPath: path)
    }
    self.permissions = permissions
  }

  func unlock() {
    for (path, permission) in permissions {
      try? FileManager.default.setAttributes([.posixPermissions: permission], ofItemAtPath: path)
    }
  }
}

/// A pool on the database in `directory`, with `NyxDatabase`'s configuration and the test
/// passphrase, and no reader open yet.
private func keyedPool(at directory: TestDirectory) throws -> DatabasePool {
  try DatabasePool(
    path: directory.databaseURL.path(percentEncoded: false),
    configuration: NyxDatabase.configuration(
      DatabasePassphrase(taking: SecretBytes(copying: testPassphrase))))
}

/// A new connection to the database in `directory`, keyed as `NyxDatabase` keys one.
private func plainKeyedQueue(at directory: TestDirectory) throws -> DatabaseQueue {
  try DatabaseQueue(
    path: directory.databaseURL.path(percentEncoded: false),
    configuration: NyxDatabase.configuration(
      DatabasePassphrase(taking: SecretBytes(copying: testPassphrase))))
}
