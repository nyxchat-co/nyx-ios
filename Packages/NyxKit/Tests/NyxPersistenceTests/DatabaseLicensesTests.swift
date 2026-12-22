import Foundation
import Testing

@testable import NyxPersistence

/// GRDB's and SQLCipher's licences ship with the database, and the repository's notices carry
/// them.
struct DatabaseLicensesTests {
  /// The end of Zetetic's licence in SQLCipher's `LICENSE.md`, before the SQLite README it
  /// appends.
  static let sqlcipherLicenseEnd = "SOFTWARE, EVEN IF ADVISED OF THE POSSIBILITY OF SUCH DAMAGE.\n"

  @Test("GRDB's and SQLCipher's licences are bundled, GRDB's as vendored")
  func bundled() throws {
    let files = DatabaseLicenses.files
    #expect(files.map(\.lastPathComponent) == ["GRDB-LICENSE.txt", "SQLCipher-LICENSE.md"])
    let grdb = try String(contentsOf: try #require(files.first), encoding: .utf8)
    let sqlcipher = try String(contentsOf: try #require(files.last), encoding: .utf8)
    let vendored = try String(
      contentsOf: repositoryRoot.appending(path: "Packages/Vendor/GRDB/LICENSE"), encoding: .utf8)

    #expect(grdb == vendored)
    #expect(grdb.hasPrefix("Copyright (C) 2015-2025 Gwendal Roué\n"))
    #expect(
      sqlcipher.hasPrefix(
        "## Community Edition Open Source License\n\nCopyright (c) 2025, ZETETIC LLC\n"))
    #expect(sqlcipher.contains(Self.sqlcipherLicenseEnd))
  }

  @Test("THIRD_PARTY_NOTICES.md carries GRDB's licence and Zetetic's licence of SQLCipher")
  func notices() throws {
    let files = DatabaseLicenses.files
    let grdb = try String(contentsOf: try #require(files.first), encoding: .utf8)
    let sqlcipher = try String(contentsOf: try #require(files.last), encoding: .utf8)
    let zetetic = try #require(sqlcipher.range(of: Self.sqlcipherLicenseEnd))
    let notices = try String(
      contentsOf: repositoryRoot.appending(path: "THIRD_PARTY_NOTICES.md"), encoding: .utf8)

    #expect(notices.contains(grdb))
    #expect(notices.contains(String(sqlcipher[..<zetetic.upperBound])))
  }
}
