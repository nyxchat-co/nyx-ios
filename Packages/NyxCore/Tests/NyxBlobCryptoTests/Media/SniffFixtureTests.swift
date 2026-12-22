import Foundation
import NyxFixtures
import Testing

@testable import NyxBlobCrypto

/// The port of nyx-android's `SniffFixtureTest`: `MediaSniffer` against the shared ZIP container
/// vectors (`sniff_fixture.json`, `docs/protocols/attachments.md`, "On the device").
///
/// `Tests/Fixtures/sniff_fixture.json` is nyx-android's `app/src/test/resources/sniff_fixture.json`
/// byte for byte, and the gateway commits the same file and checks its own sniffer against it, so
/// the sniffers name a ZIP container the same way. The vectors were written by nyx-android's
/// `SniffFixtureGenerator`, whose expected types are written out by hand.
struct SniffFixtureTests {
  /// Also recorded in `docs/protocols/attachments.md`, "On the device" and
  /// `Tests/Fixtures/PROVENANCE.md`; nyx-android's `SniffFixtureTest` and the organisation gateway pin the
  /// same value.
  static let fixtureSHA256 = "b9d95c2a087958fdd3b476314ee56a693684ea567845bbab25499de0e7ae59e7"

  private static let resource = "sniff_fixture.json"

  private struct Fixture: Decodable {
    struct Case: Decodable {
      let name: String
      let rule: String
      let headHex: String
      let expectedMediaType: String

      enum CodingKeys: String, CodingKey {
        case name
        case rule
        case headHex = "head_hex"
        case expectedMediaType = "expected_media_type"
      }
    }

    let headSize: Int
    let rules: [String: String]
    let cases: [Case]

    enum CodingKeys: String, CodingKey {
      case headSize = "head_size"
      case rules
      case cases
    }
  }

  private func bytes() throws -> Data { try Fixtures.data(Self.resource) }

  private func fixture() throws -> Fixture {
    try JSONDecoder().decode(Fixture.self, from: bytes())
  }

  @Test("should be the committed fixture whose hash attachments md records")
  func isCommittedFixture() throws {
    // The gateway commits this file byte for byte; a change here has to be made there too.
    #expect(NyxBlobReference.hex(NyxBlobReference.sha256(try bytes())) == Self.fixtureSHA256)
  }

  @Test("should be exactly what the generator writes")
  func isWhatTheGeneratorWrites() throws {
    #expect(SniffFixtureGenerator.generate() == String(decoding: try bytes(), as: UTF8.self))
  }

  @Test("should read as many bytes as the sniffer does")
  func readsAsManyBytesAsTheSniffer() throws {
    #expect(try fixture().headSize == MediaSniffer.headSize)
  }

  @Test("should pin every rule it lists with a case of its own name")
  func pinsEveryRule() throws {
    let fixture = try fixture()
    let names = fixture.cases.map(\.name)

    #expect(Set(fixture.rules.keys) == Set(fixture.cases.map(\.rule)))
    #expect(names.count == Set(names).count)
  }

  @Test("should sniff every case as the fixture says")
  func sniffsEveryCase() throws {
    for testCase in try fixture().cases {
      // Given
      let head = [UInt8](try NyxBlobReference.unhex(testCase.headHex))
      let expected = testCase.expectedMediaType
      #expect(
        SniffedType.allCases.contains { $0.mediaType == expected },
        "\(testCase.name) expects a type the sniffer has")

      // When
      let sniffed = MediaSniffer.sniff(head)

      // Then
      #expect(sniffed.mediaType == expected, "\(testCase.name)")
    }
  }

  // MARK: - Not in SniffFixtureTest

  @Test("records the fixture in PROVENANCE.md with the sha256 of its bytes")
  func recordsTheFixtureInProvenance() throws {
    let provenance = String(decoding: try Fixtures.data("PROVENANCE.md"), as: UTF8.self)
    let row = provenance.split(separator: "\n").filter { $0.hasPrefix("| `\(Self.resource)` |") }

    #expect(row.count == 1)
    #expect(row.first?.hasSuffix("| `\(Self.fixtureSHA256)` |") == true)
  }
}
