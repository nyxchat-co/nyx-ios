import Foundation
import NyxFixtures
import Testing

/// `directory_fixture.json` against `PROVENANCE.md`: its row pins the bytes the tests read.
struct DirectoryFixtureTests {
  @Test("records directory_fixture.json in PROVENANCE.md with the sha256 of its bytes")
  func recordsTheFixture() throws {
    let provenance = String(decoding: try Fixtures.data("PROVENANCE.md"), as: UTF8.self)
    let rows = provenance.split(separator: "\n").filter {
      $0.hasPrefix("| `\(DirectoryFixture.resource)`")
    }
    let row = try #require(rows.count == 1 ? rows.first : nil)
    let cells = row.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }

    #expect(cells[1].hasPrefix("navia-server: `tests/fixtures/directory_fixture.json`"))
    #expect(cells[2] == "`6c58478`")
    #expect(cells[3] == "`\(sha256Hex(try Fixtures.data(DirectoryFixture.resource)))`")
  }
}
