import CryptoKit
import Foundation
import NyxFixtures
import Testing

/// The body fixtures against `PROVENANCE.md`: each has a row, and its bytes are the ones the row
/// pins.
struct BodyFixtureProvenanceTests {
  @Test("records every body fixture in PROVENANCE.md with the sha256 of its bytes")
  func recordsEveryBodyFixture() throws {
    let provenance = String(decoding: try Fixtures.data("PROVENANCE.md"), as: UTF8.self)
    var recorded: [String: String] = [:]
    for line in provenance.split(separator: "\n") where line.hasPrefix("| `body_") {
      let cells = line.split(separator: "|").map { $0.trimmingCharacters(in: .whitespaces) }
      let name = cells[0].trimmingCharacters(in: CharacterSet(charactersIn: "`"))
      recorded[name] = cells[cells.count - 1].trimmingCharacters(
        in: CharacterSet(charactersIn: "`"))
    }
    let files = try FileManager.default.contentsOfDirectory(
      atPath: Fixtures.directory.path(percentEncoded: false)
    )
    .filter { $0.hasPrefix("body_") }

    #expect(Set(files) == Set(recorded.keys))
    for name in files.sorted() {
      let digest = SHA256.hash(data: try Fixtures.data(name)).map { String(format: "%02x", $0) }
        .joined()
      #expect(recorded[name] == digest, "\(name)")
    }
  }
}
