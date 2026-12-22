import Foundation
import Testing

@testable import NyxPersistence

@Suite(.timeLimit(.minutes(1)))
struct DiagEventStoreTests {
  private let directory: TestDirectory
  private let store: DiagEventStore

  init() throws {
    directory = try TestDirectory()
    store = DiagEventStore(database: try openDatabase(in: directory))
  }

  @Test("lines come back in the order they were stored, across batches")
  func keepsTheOrderOfInsertion() async throws {
    try await store.append([(t: 600, line: "a"), (t: 600, line: "b")])
    try await store.append([(t: 0, line: "c")])

    #expect(try await store.lines() == ["a", "b", "c"])
  }

  @Test("a sweep drops what is older than the cutoff, then all but the newest keep")
  func sweepsByAgeAndCount() async throws {
    try await store.append((0..<6).map { (t: Int64($0) * 600, line: "line \($0)") })

    try await store.sweep(before: 600, keep: 4)

    #expect(try await store.lines() == ["line 2", "line 3", "line 4", "line 5"])
  }

  @Test("clear empties the log")
  func clears() async throws {
    try await store.append([(t: 0, line: "a")])

    try await store.clear()

    #expect(try await store.lines().isEmpty)
  }
}
