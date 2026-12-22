import Foundation
import NyxFixtures
import Testing

@testable import NyxAppCore

/// Checks that the NyxKit test targets build against the whole module graph and run under Swift
/// Testing with `xcodebuild test` on the iOS Simulator.
struct SmokeTests {
  @Test("the shared fixtures directory of NyxCore is readable from a test")
  func fixturesDirectoryIsReadable() throws {
    let provenance = try Fixtures.data("PROVENANCE.md")
    #expect(!provenance.isEmpty)
  }
}
