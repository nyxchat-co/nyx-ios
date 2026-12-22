import Foundation
import Testing

/// The shipping app binary resolves its SQLite functions to SQLCipher, not to the plain SQLite
/// inside Navia's static library, and so opens the vault database encrypted.
@Suite(.timeLimit(.minutes(1)))
struct SQLCipherInAppTests {
  typealias Open =
    @convention(c) (
      UnsafePointer<CChar>?, UnsafeMutablePointer<OpaquePointer?>?, Int32, UnsafePointer<CChar>?
    ) -> Int32
  typealias Prepare =
    @convention(c) (
      OpaquePointer?, UnsafePointer<CChar>?, Int32, UnsafeMutablePointer<OpaquePointer?>?,
      UnsafeMutablePointer<UnsafePointer<CChar>?>?
    ) -> Int32
  typealias Step = @convention(c) (OpaquePointer?) -> Int32
  typealias ColumnText = @convention(c) (OpaquePointer?, Int32) -> UnsafePointer<UInt8>?
  typealias Release = @convention(c) (OpaquePointer?) -> Int32

  private func symbol<T>(_ name: String, as type: T.Type) throws -> T {
    let address = try #require(dlsym(UnsafeMutableRawPointer(bitPattern: -2), name))
    return unsafeBitCast(address, to: type)
  }

  @Test("sqlite3_open_v2 in the app process is SQLCipher's")
  func sqliteIsSQLCipher() throws {
    let address = try #require(dlsym(UnsafeMutableRawPointer(bitPattern: -2), "sqlite3_open_v2"))
    var image = Dl_info()

    #expect(dladdr(address, &image) != 0)
    let path = try #require(image.dli_fname.map { String(cString: $0) })
    #expect(path.hasSuffix("/SQLCipher.framework/SQLCipher"), "sqlite3_open_v2 is in \(path)")
  }

  @Test("the app process reports a SQLCipher version")
  func cipherVersion() throws {
    let open = try symbol("sqlite3_open_v2", as: Open.self)
    let prepare = try symbol("sqlite3_prepare_v2", as: Prepare.self)
    let step = try symbol("sqlite3_step", as: Step.self)
    let text = try symbol("sqlite3_column_text", as: ColumnText.self)
    let finalize = try symbol("sqlite3_finalize", as: Release.self)
    let close = try symbol("sqlite3_close", as: Release.self)
    var db: OpaquePointer?
    var statement: OpaquePointer?
    defer {
      _ = finalize(statement)
      _ = close(db)
    }

    #expect(open(":memory:", &db, 0x06, nil) == 0)
    #expect(prepare(db, "PRAGMA cipher_version", -1, &statement, nil) == 0)
    #expect(step(statement) == 100)
    let version = text(statement, 0).map { String(cString: $0) }
    #expect(version?.isEmpty == false)
  }
}
