import Foundation
import GRDB
import NyxDomain
import NyxTestSupport
import Testing

@testable import NyxPersistence

/// The database is SQLCipher's: encrypted on disk, unreadable without its passphrase or with
/// another, and refused on a connection whose SQLite is not SQLCipher.
@Suite(.timeLimit(.minutes(1)))
struct CipherTests {
  /// The first 16 bytes of every plain SQLite database file.
  static let plainHeader = Array("SQLite format 3\0".utf8)

  @Test("the file does not start with SQLite's plain header, and holds no row in the clear")
  func fileIsEncrypted() async throws {
    let directory = try TestDirectory()
    let database = try openDatabase(in: directory)
    try await database.write { db in
      try insertConversation(db, id: "conversation-1", name: "Plaintext-Marker-Ana")
    }
    try database.close()

    let bytes = try Data(contentsOf: directory.databaseURL)

    #expect(bytes.count >= 4096)
    #expect(Array(bytes.prefix(16)) != Self.plainHeader)
    #expect(bytes.range(of: Data("Plaintext-Marker-Ana".utf8)) == nil)
    #expect(bytes.range(of: Data("CREATE TABLE".utf8)) == nil)
  }

  @Test("a plain SQLite connection, without a passphrase, cannot read the file")
  func openWithoutPassphraseFails() async throws {
    let directory = try TestDirectory()
    let database = try openDatabase(in: directory)
    try await database.write { db in try insertConversation(db, id: "conversation-1") }
    try database.close()

    let error = #expect(throws: DatabaseError.self) {
      let queue = try DatabaseQueue(path: directory.databaseURL.path(percentEncoded: false))
      _ = try queue.read { db in try count(db, "conversations") }
    }
    #expect(error?.resultCode == .SQLITE_NOTADB)
  }

  @Test("another passphrase does not open the file, and leaves it as it was")
  func openWithWrongPassphraseFails() async throws {
    let directory = try TestDirectory()
    let database = try openDatabase(in: directory)
    try await database.write { db in try insertConversation(db, id: "conversation-1") }
    try database.close()
    let before = try contents(of: directory.databaseURL)
    #expect(before.contains { $0.contains("conversation-1") })

    let error = #expect(throws: DatabaseError.self) {
      try openDatabase(in: directory, passphrase: otherPassphrase)
    }
    #expect(error?.resultCode == .SQLITE_NOTADB)
    #expect(try contents(of: directory.databaseURL) == before)

    let reopened = try openDatabase(in: directory)
    defer { try? reopened.close() }
    #expect(try await reopened.read { db in try count(db, "conversations") } == 1)
  }

  @Test("every connection reports a SQLCipher version")
  func cipherVersion() async throws {
    let directory = try TestDirectory()
    let database = try openDatabase(in: directory)
    defer { try? database.close() }

    let version = try await database.read { db in
      try String.fetchOne(db, sql: "PRAGMA cipher_version")
    }

    #expect(version?.isEmpty == false)
  }

  @Test("a connection without a SQLCipher version is refused")
  func requireSQLCipher() throws {
    #expect(throws: NyxDatabaseError.notSQLCipher) {
      try NyxDatabase.requireSQLCipher(version: nil)
    }
    #expect(throws: NyxDatabaseError.notSQLCipher) { try NyxDatabase.requireSQLCipher(version: "") }
    try NyxDatabase.requireSQLCipher(version: "4.10.0 community")
  }

  @Test("an empty passphrase is refused, and leaves no database behind")
  func emptyPassphraseRefused() throws {
    let directory = try TestDirectory()

    #expect(throws: NyxDatabaseError.emptyPassphrase) {
      try openDatabase(in: directory, passphrase: [])
    }
    let size =
      try? FileManager.default
      .attributesOfItem(atPath: directory.databaseURL.path(percentEncoded: false))[.size] as? Int
    #expect((size ?? 0) == 0)
  }

  @Test("a closed key gate opens nothing and creates nothing")
  func closedGate() throws {
    let directory = try TestDirectory()
    let provider = FakeDatabasePassphraseProvider(passphrase: testPassphrase)
    provider.refuse(with: KeyGateClosedError(site: .databasePassphrase))

    #expect(throws: KeyGateClosedError.self) {
      try NyxDatabase.open(passphraseProvider: provider, directory: directory.url)
    }
    #expect(!FileManager.default.fileExists(atPath: directory.url.path(percentEncoded: false)))
    #expect(provider.handedOutCount == 0)
  }
}
