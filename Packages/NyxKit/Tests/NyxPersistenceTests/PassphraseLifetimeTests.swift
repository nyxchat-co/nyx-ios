import Foundation
import GRDB
import NyxDomain
import NyxFoundation
import NyxTestSupport
import Testing

@testable import NyxPersistence

/// The database holds its passphrase for as long as it is open, for the connections it opens with
/// it, and wipes it when it closes, when it is released, and when the open fails.
@Suite(.timeLimit(.minutes(1)))
struct PassphraseLifetimeTests {
  @Test("every reader is keyed with the one passphrase handed out, which the database keeps")
  func readersKeyed() async throws {
    let directory = try TestDirectory()
    let provider = FakeDatabasePassphraseProvider(passphrase: testPassphrase)
    let database = try NyxDatabase.open(passphraseProvider: provider, directory: directory.url)
    defer { try? database.close() }
    try await database.write { db in try insertConversation(db, id: "conversation-1") }

    // Reads that wait for each other run on every reader connection at once
    let counts = try await overlappingReads(NyxDatabase.readerCount, of: database)

    #expect(counts == Array(repeating: 1, count: NyxDatabase.readerCount))
    #expect(provider.handedOutCount == 1)
    #expect(provider.handedOutBytes == [testPassphrase])
  }

  @Test("close wipes the passphrase, and nothing reads afterwards")
  func closeWipes() async throws {
    let directory = try TestDirectory()
    let provider = FakeDatabasePassphraseProvider(passphrase: testPassphrase)
    let database = try NyxDatabase.open(passphraseProvider: provider, directory: directory.url)
    _ = try await database.read { db in try count(db, "conversations") }
    #expect(provider.handedOutBytes == [testPassphrase])

    try database.close()

    #expect(provider.handedOutBytes == [[UInt8](repeating: 0, count: testPassphrase.count)])
    await #expect(throws: (any Error).self) {
      try await database.read { db in try count(db, "conversations") }
    }
  }

  @Test("releasing the database without closing it wipes the passphrase")
  func releaseWipes() async throws {
    let directory = try TestDirectory()
    let provider = FakeDatabasePassphraseProvider(passphrase: testPassphrase)
    do {
      let database = try NyxDatabase.open(passphraseProvider: provider, directory: directory.url)
      _ = try await database.read { db in try count(db, "conversations") }
      withExtendedLifetime(database) {
        #expect(provider.handedOutBytes == [testPassphrase])
      }
    }

    #expect(provider.handedOutBytes == [[UInt8](repeating: 0, count: testPassphrase.count)])
  }

  @Test("an open that fails wipes the passphrase it was handed")
  func failedOpenWipes() async throws {
    let directory = try TestDirectory()
    try openDatabase(in: directory).close()
    let provider = FakeDatabasePassphraseProvider(passphrase: otherPassphrase)

    #expect(throws: ChatsDamagedError()) {
      try NyxDatabase.open(passphraseProvider: provider, directory: directory.url)
    }

    #expect(provider.handedOutBytes == [[UInt8](repeating: 0, count: otherPassphrase.count)])
  }

  @Test("an open whose schema step fails wipes the passphrase it was handed")
  func failedSchemaWipes() throws {
    struct SchemaFailure: Error {}
    let directory = try TestDirectory()
    let provider = FakeDatabasePassphraseProvider(passphrase: testPassphrase)

    #expect(throws: SchemaFailure.self) {
      try NyxDatabase.open(
        passphraseProvider: provider, directory: directory.url,
        applySchema: { _ in throw SchemaFailure() })
    }

    #expect(provider.handedOutBytes == [[UInt8](repeating: 0, count: testPassphrase.count)])
  }

  @Test("a wiped holder keys no connection")
  func wipedHolderRefuses() throws {
    let passphrase = DatabasePassphrase(taking: SecretBytes(copying: testPassphrase))
    #expect(passphrase.isAvailable)

    passphrase.wipe()

    #expect(!passphrase.isAvailable)
    let queue = try DatabaseQueue()
    #expect(throws: NyxDatabaseError.closed) {
      try queue.inDatabase { db in try passphrase.key(db) }
    }
  }

  @Test("the passphrase reaches SQLCipher without a copy")
  func borrowingDoesNotCopy() throws {
    let secret = SecretBytes(copying: testPassphrase)
    try secret.withUnsafeBytes { bytes in
      let data = DatabasePassphrase.borrowing(try #require(bytes.baseAddress), count: bytes.count)
      data.withUnsafeBytes { borrowed in
        #expect(borrowed.baseAddress == bytes.baseAddress)
        #expect(Array(borrowed) == testPassphrase)
      }
    }
  }

  @Test("the raw-key spec is x', the key as 64 lowercase hex digits, and '")
  func rawKeySpecLayout() {
    let key = [UInt8](0..<32)

    let spec = DatabasePassphrase.rawKeySpec(key)

    #expect(spec.count == 67)
    #expect(
      spec == Array("x'000102030405060708090a0b0c0d0e0f101112131415161718191a1b1c1d1e1f'".utf8))
  }

  @Test("a database opens with its key as a raw-key spec and not with the raw 32 bytes")
  func opensWithRawKeySpecOnly() async throws {
    let directory = try TestDirectory()
    try openDatabase(in: directory).close()
    let url = directory.databaseURL.path(percentEncoded: false)

    let spec = Data(DatabasePassphrase.rawKeySpec(testPassphrase))
    var specConfiguration = Configuration()
    specConfiguration.prepareDatabase { db in try db.usePassphrase(spec) }
    let queue = try DatabaseQueue(path: url, configuration: specConfiguration)
    let opened = try await queue.read { db in try count(db, "conversations") }
    #expect(opened == 0)
    try queue.close()

    #expect(throws: DatabaseError.self) {
      var rawConfiguration = Configuration()
      rawConfiguration.prepareDatabase { db in try db.usePassphrase(Data(testPassphrase)) }
      let queue = try DatabaseQueue(path: url, configuration: rawConfiguration)
      try queue.read { db in try count(db, "conversations") }
    }
  }
}
