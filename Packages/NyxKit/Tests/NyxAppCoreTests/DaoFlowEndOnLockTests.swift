import Foundation
import Testing

/// nyx-android's `DaoFlowEndOnLockTest`: a DAO `Flow` told of a change after the lock re-queries
/// into the key gate's refusal and ends with it, so each is exposed through `endOnLock()` where
/// it first leaves the DAO, and the test finds every one that is not.
///
/// On iOS the observation is not a flow per DAO method but one function. Every store's observing
/// method goes through `NyxDatabase.observe(_:)` to `StoreObservation`, which registers each
/// stream in the database's `ObservationRegistry`, and the lock ends them all through it
/// (`NyxDatabaseLockTests`). An observation made another way would outlive the lock and read into
/// the closed database, so GRDB's observation types are named in that one file and nowhere else.
/// The scan blanks comments, so the doc comments of the stores, which say "`ValueObservation`",
/// do not count.
struct DaoFlowEndOnLockTests {
  static let observation =
    "Packages/NyxKit/Sources/NyxPersistence/Stores/Support/StoreObservation.swift"

  /// GRDB's ways to observe the database: `ValueObservation`, the observation of a region, and
  /// the values of an observation as a stream.
  static var grdbObservation: Regex<Substring> {
    /\b(?:ValueObservation|DatabaseRegionObservation|asyncValues)\b/
  }

  @Test("GRDB's observations are made in StoreObservation.swift and nowhere else")
  func onlyStoreObservation() throws {
    let naming = try SourceScan.files(matching: Self.grdbObservation)

    #expect(naming == [Self.observation])
  }

  @Test("the scan sees the observation in its one file, not only in comments")
  func scanIsNotVacuous() throws {
    let code = try #require(try SourceScan.code(of: Self.observation))

    #expect(SourceScan.names(code, /\bValueObservation\b/))
    #expect(try SourceScan.paths().contains(Self.observation))
  }

  @Test("NyxDatabase makes a stream in one place, and StoreObservation registers it")
  func streamsAreRegistered() throws {
    let code = try #require(
      try SourceScan.code(of: "Packages/NyxKit/Sources/NyxPersistence/Database/NyxDatabase.swift"))

    // observe(_:) hands the pool, the registry and the read to StoreObservation
    #expect(SourceScan.references(in: code, /\bStoreObservation\.stream\b/).count == 1)
    let observation = try #require(try SourceScan.code(of: Self.observation))
    #expect(SourceScan.references(in: observation, /\bregistry\.register\b/).count == 1)
  }
}
