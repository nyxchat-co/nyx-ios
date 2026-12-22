import Foundation
import GRDB
@preconcurrency import Navia
import NyxTestSupport
import SQLCipher
import Testing

@testable import NyxPersistence

/// The database runs on SQLCipher in a binary that links Navia beside it, as the app does.
///
/// Navia's static library carries a plain SQLite of its own, the `sqlite3_*` functions of its
/// `sqlite3.o`, which its SQLx store calls. Were the linker to load that member, its functions
/// would take the place of SQLCipher's for every caller in the binary, GRDB's too, and every open
/// would fail (`PRAGMA cipher_version` reports nothing). NyxPersistenceTests links no Navia; this
/// target links NyxAppCore, the composition root the app links, and with it every module.
@Suite(.timeLimit(.minutes(1)))
struct SQLCipherLinkingTests {
  /// The first 16 bytes of every plain SQLite database file.
  static let plainHeader = Data("SQLite format 3\0".utf8)

  /// The type of `sqlite3_open_v2`, which GRDB opens each connection with.
  typealias OpenFunction =
    @convention(c) (
      UnsafePointer<CChar>?, UnsafeMutablePointer<OpaquePointer?>?, Int32, UnsafePointer<CChar>?
    ) -> Int32

  @Test("the SQLite functions this binary calls are SQLCipher's, from its framework")
  func sqliteFunctionsAreSQLCipher() throws {
    let open: OpenFunction = sqlite3_open_v2
    var image = Dl_info()

    #expect(dladdr(unsafeBitCast(open, to: UnsafeRawPointer.self), &image) != 0)
    let path = try #require(image.dli_fname.map { String(cString: $0) })
    #expect(path.hasSuffix("/SQLCipher.framework/SQLCipher"), "sqlite3_open_v2 is in \(path)")
  }

  @Test("NyxDatabase opens on SQLCipher and writes an encrypted file")
  func databaseIsEncrypted() async throws {
    let directory = FileManager.default.temporaryDirectory
      .appending(path: "SQLCipherLinkingTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    defer { try? FileManager.default.removeItem(at: directory) }
    let passphrase: [UInt8] = (0..<32).map { UInt8(truncatingIfNeeded: $0 &* 37 &+ 11) }
    let database = try NyxDatabase.open(
      passphraseProvider: FakeDatabasePassphraseProvider(passphrase: passphrase),
      directory: directory)

    let version = try await database.read { db in
      try String.fetchOne(db, sql: "PRAGMA cipher_version")
    }
    try database.close()
    let header = try FileHandle(forReadingFrom: database.url).read(upToCount: 16)

    #expect(version?.isEmpty == false)
    #expect(header?.count == 16)
    #expect(header != Self.plainHeader)
  }

  @Test("Navia's store opens and round-trips in the same binary")
  func naviaStoreWorks() async throws {
    let directory = FileManager.default.temporaryDirectory
      .appending(path: "SQLCipherLinkingTests-\(UUID().uuidString)", directoryHint: .isDirectory)
    try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
    defer { try? FileManager.default.removeItem(at: directory) }
    let path = directory.appending(path: "navia.db").path(percentEncoded: false)
    let navia = DidComInterface(path: path)
    try await navia.open(path: path, seed: Data(repeating: 42, count: 32))
    let items = [KeyValue(key: "alpha", value: "1", metadata: nil)]

    try await navia.insertBatch(category: "linking", items: items)

    #expect(try await navia.getBatch(category: "linking", keys: ["alpha"]) == items)
  }
}
