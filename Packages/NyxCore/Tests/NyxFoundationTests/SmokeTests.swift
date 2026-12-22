import Foundation
import NyxFixtures
import Testing

@testable import NyxFoundation

/// Checks that the NyxCore test targets run under Swift Testing, with `swift test` on macOS and
/// with `xcodebuild test` on the iOS Simulator.
struct SmokeTests {
  @Test("the shared fixtures directory is readable from a test")
  func fixturesDirectoryIsReadable() throws {
    let provenance = try Fixtures.data("PROVENANCE.md")
    #expect(!provenance.isEmpty)
  }
}
