import Foundation
import GRDB
import NyxDomain
import NyxFoundation
import NyxTestSupport
import Testing
import os

@testable import NyxPersistence

/// A database file that is damaged is never deleted or made again: the open refuses it, and damage
/// that a query meets in an open session is told to the session, which locks.
@Suite(.timeLimit(.minutes(2)))
struct DamagedDatabaseTests {
  private let pageSize = 4096
  private let directory: TestDirectory
  private let provider = FakeDatabasePassphraseProvider(passphrase: testPassphrase)

  init() throws {
    directory = try TestDirectory()
  }

  @Test("a file damaged on its first page is refused, left as it was, and its key wiped")
  func firstPage() async throws {
    try await makeFile()
    try overwrite(at: 100)
    let before = try Data(contentsOf: directory.databaseURL)

    #expect(throws: ChatsDamagedError()) {
      try NyxDatabase.open(passphraseProvider: provider, directory: directory.url)
    }

    #expect(try Data(contentsOf: directory.databaseURL) == before)
    #expect(provider.handedOutBytes == [[UInt8](repeating: 0, count: testPassphrase.count)])
  }

  @Test("a file cut short is refused, and left as it was", arguments: [1_000, 9_000, 12_288])
  func truncated(length: Int) async throws {
    try await makeFile()
    try FileHandle(forWritingTo: directory.databaseURL).truncate(atOffset: UInt64(length))
    let before = try Data(contentsOf: directory.databaseURL)

    #expect(throws: ChatsDamagedError()) {
      try NyxDatabase.open(passphraseProvider: provider, directory: directory.url)
    }

    #expect(try Data(contentsOf: directory.databaseURL) == before)
  }

  @Test(
    "a missing or empty file of a phone that was set up is damage, and no new file is made",
    arguments: [false, true])
  func missingFile(empty: Bool) async throws {
    try FileManager.default.createDirectory(at: directory.url, withIntermediateDirectories: true)
    if empty { try Data().write(to: directory.databaseURL) }
    let database = NyxDatabase(passphraseProvider: provider, directory: directory.url)

    await #expect(throws: ChatsDamagedError()) {
      try await database.openForSession(mustExist: true)
    }

    #expect(((try? Data(contentsOf: directory.databaseURL))?.count ?? 0) == 0)
    #expect(provider.handedOutCount == 0)
    // A new installation, a restore and a transfer make theirs
    try await database.openForSession(mustExist: false)
    #expect(try await database.read { db in try userVersion(db) } == AppDatabaseSchema.version)
    await database.closeForLock()
  }

  @Test("a page that fails its check, met in an open session, fails as damage and the rest reads")
  func pageInTheSession() async throws {
    let page = try await makeFile()
    try overwrite(at: (page - 1) * pageSize + 2_000)
    let told = Told()
    let database = NyxDatabase(passphraseProvider: provider, directory: directory.url)
    try await database.openForSession(onDamaged: told.report)

    for _ in 0..<2 {
      await #expect(throws: ChatsDamagedError()) {
        try await database.read { db in try contentsOfMessages(db) }
      }
    }
    #expect(told.count == 1)

    // The pages that are intact still read, on a reader that is not the one that met the page
    #expect(try await database.read { db in try count(db, "conversations") } == 1)
    try await database.write { db in try insertConversation(db, id: "conversation-2") }
    #expect(try await database.read { db in try count(db, "conversations") } == 2)
    await database.closeForLock()
  }

  @Test("a write that meets a damaged page fails as damage, and the next write goes through")
  func pageInAWrite() async throws {
    let page = try await makeFile()
    try overwrite(at: (page - 1) * pageSize + 2_000)
    let database = NyxDatabase(passphraseProvider: provider, directory: directory.url)
    try await database.openForSession(onDamaged: {})
    defer { Task { await database.closeForLock() } }

    await #expect(throws: ChatsDamagedError()) {
      try await database.write { db in try db.execute(sql: "UPDATE messages SET content = 'x'") }
    }

    #expect(try await database.write { db in try count(db, "conversations") } == 1)
    try await database.write { db in try insertConversation(db, id: "conversation-2") }
    #expect(try await database.read { db in try count(db, "conversations") } == 2)
  }

  @Test("an observation of intact pages goes on after a write met a damaged page")
  func observationSurvivesTheWriterReplacement() async throws {
    let page = try await makeFile()
    try overwrite(at: (page - 1) * pageSize + 2_000)
    let database = NyxDatabase(passphraseProvider: provider, directory: directory.url)
    try await database.openForSession(onDamaged: {})
    defer { Task { await database.closeForLock() } }
    var counts = database.observe({ db in try count(db, "conversations") }).makeAsyncIterator()
    #expect(try await counts.next() == 1)

    await #expect(throws: ChatsDamagedError()) {
      try await database.write { db in try db.execute(sql: "UPDATE messages SET content = 'x'") }
    }
    try await database.write { db in try insertConversation(db, id: "conversation-2") }

    // The observation can tell the old count once more before the new one
    var count = try #require(try await counts.next())
    while count == 1 { count = try #require(try await counts.next()) }
    #expect(count == 2)
  }

  @Test("a backup's open leaves the hook of the session where it was")
  func hookSurvivesAnotherOpen() async throws {
    let page = try await makeFile()
    try overwrite(at: (page - 1) * pageSize + 2_000)
    let told = Told()
    let database = NyxDatabase(passphraseProvider: provider, directory: directory.url)
    try await database.openForSession(onDamaged: told.report)
    try await database.openForSession()
    defer { Task { await database.closeForLock() } }

    await #expect(throws: ChatsDamagedError()) {
      try await database.read { db in try contentsOfMessages(db) }
    }
    #expect(told.count == 1)
  }

  @Test("a page that fails its check ends an observation with damage")
  func pageInAnObservation() async throws {
    let page = try await makeFile()
    try overwrite(at: (page - 1) * pageSize + 2_000)
    let told = Told()
    let database = NyxDatabase(passphraseProvider: provider, directory: directory.url)
    try await database.openForSession(onDamaged: told.report)
    defer { Task { await database.closeForLock() } }

    await #expect(throws: ChatsDamagedError()) {
      for try await _ in database.observe({ db in try contentsOfMessages(db) }) {}
    }
    #expect(told.count == 1)
  }

  @Test("a file that cannot be looked at is not a missing file")
  func unreadableDirectoryIsNotMissing() async throws {
    try await makeFile()
    let database = NyxDatabase(passphraseProvider: provider, directory: directory.url)
    try FileManager.default.setAttributes(
      [.posixPermissions: 0o000], ofItemAtPath: directory.url.path(percentEncoded: false))
    defer {
      try? FileManager.default.setAttributes(
        [.posixPermissions: 0o700], ofItemAtPath: directory.url.path(percentEncoded: false))
    }

    let error = await #expect(throws: (any Error).self) {
      try await database.openForSession(mustExist: true)
    }

    #expect(!(error is ChatsDamagedError))
  }

  @Test(
    "only a failed check or a file that is no database is damage",
    arguments: [
      (ResultCode.SQLITE_CORRUPT, true), (.SQLITE_NOTADB, true),
      (.SQLITE_BUSY, false), (.SQLITE_LOCKED, false), (.SQLITE_FULL, false),
      (.SQLITE_NOMEM, false), (.SQLITE_IOERR, false), (.SQLITE_CANTOPEN, false),
      (.SQLITE_READONLY, false),
    ])
  func whatIsDamage(code: ResultCode, isDamage: Bool) {
    #expect(NyxDatabase.isDamage(DatabaseError(resultCode: code)) == isDamage)
  }

  @Test(
    "a write that finds the disk full or failing is refused by the storage, not damaged",
    arguments: [ResultCode.SQLITE_FULL, .SQLITE_IOERR_WRITE, .SQLITE_IOERR_FSYNC])
  func storageRefusesTheWrite(code: ResultCode) async throws {
    let database = try NyxDatabase.open(passphraseProvider: provider, directory: directory.url)

    await #expect(throws: StorageUnavailableError()) {
      try await database.write { _ in throw DatabaseError(resultCode: code) }
    }
    try database.close()
  }

  @Test(
    "a database another connection holds refuses, so a message that met it is not given up",
    arguments: [ResultCode.SQLITE_BUSY, .SQLITE_BUSY_SNAPSHOT])
  func busyRefuses(code: ResultCode) async throws {
    let database = try NyxDatabase.open(passphraseProvider: provider, directory: directory.url)

    await #expect(throws: DatabaseBusyError()) {
      try await database.write { _ in throw DatabaseError(resultCode: code) }
    }
    await #expect(throws: DatabaseBusyError()) {
      try await database.read { _ in throw DatabaseError(resultCode: code) }
    }
    try database.close()
  }

  @Test(
    "a failed read says nothing about the room on the disk",
    arguments: [ResultCode.SQLITE_IOERR_READ, .SQLITE_IOERR_SHORT_READ, .SQLITE_IOERR_CORRUPTFS])
  func failedReadIsThrownAsItIs(code: ResultCode) async throws {
    let database = try NyxDatabase.open(passphraseProvider: provider, directory: directory.url)

    let error = await #expect(throws: DatabaseError.self) {
      try await database.read { _ in throw DatabaseError(resultCode: code) }
    }
    #expect(error?.extendedResultCode == code)
    try database.close()
  }

  @Test("an open that fails for a busy file or a full disk throws that, not damage")
  func notDamageAtOpen() throws {
    for code in [ResultCode.SQLITE_BUSY, .SQLITE_FULL, .SQLITE_NOMEM] {
      let error = #expect(throws: DatabaseError.self) {
        try NyxDatabase.open(
          passphraseProvider: provider, directory: directory.url,
          applySchema: { _ in throw DatabaseError(resultCode: code) })
      }
      #expect(error?.resultCode == code)
    }
  }

  // MARK: - Fixtures

  /// A file with a conversation and some messages, closed. Returns the page of `messages`.
  @discardableResult
  private func makeFile() async throws -> Int {
    let database = try NyxDatabase.open(
      passphraseProvider: FakeDatabasePassphraseProvider(passphrase: testPassphrase),
      directory: directory.url)
    try await database.write { db in
      try insertConversation(db, id: "conversation-1")
      for i in 0..<40 {
        try insertMessage(db, id: "message-\(i)", conversationId: "conversation-1")
      }
    }
    let page = try await database.read { db in
      try Int.fetchOne(db, sql: "SELECT rootpage FROM sqlite_master WHERE name = 'messages'")
    }
    // The rows are in the file itself only after a checkpoint
    try await database.compact()
    try database.close()
    return try #require(page)
  }

  private func overwrite(at offset: Int) throws {
    let handle = try FileHandle(forWritingTo: directory.databaseURL)
    defer { try? handle.close() }
    try handle.seek(toOffset: UInt64(offset))
    try handle.write(contentsOf: Data(repeating: 0xA5, count: 64))
  }
}

/// Reads the rows themselves: a count is taken from an index, which never meets the table's page.
private func contentsOfMessages(_ db: Database) throws -> Int {
  try String.fetchAll(db, sql: "SELECT content FROM messages").count
}

private final class Told: Sendable {
  private let counter = OSAllocatedUnfairLock(initialState: 0)

  var count: Int { counter.withLock { $0 } }

  var report: @Sendable () -> Void { { [counter] in counter.withLock { $0 += 1 } } }
}
