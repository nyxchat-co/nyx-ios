import Foundation
import Testing

@testable import NyxPersistence

/// The port of nyx-android's `ChatDeleteOutboxDao`, on a real database: the order requests are
/// owed in, the IGNORE that keeps the first row of a pair, and the count a remove reports.
@Suite(.timeLimit(.minutes(1)))
struct ChatDeleteOutboxStoreTests {
  private let directory: TestDirectory
  private let store: ChatDeleteOutboxStore

  init() throws {
    directory = try TestDirectory()
    store = ChatDeleteOutboxStore(database: try openDatabase(in: directory))
  }

  @Test("should list the requests owed oldest first, and keep the first row of a pair")
  func listsOldestFirstAndKeepsTheFirstRow() async throws {
    try await store.enqueue(
      ChatDeleteOutboxRecord(ourDid: "did:key:zA", peerDid: "did:key:zB", queuedAt: 2_000))
    try await store.enqueue(
      ChatDeleteOutboxRecord(ourDid: "did:key:zC", peerDid: "did:key:zD", queuedAt: 1_000))
    try await store.enqueue(
      ChatDeleteOutboxRecord(ourDid: "did:key:zA", peerDid: "did:key:zB", queuedAt: 3_000))

    let all = try await store.getAll()

    #expect(all.map(\.queuedAt) == [1_000, 2_000])
    #expect(all.map(\.ourDid) == ["did:key:zC", "did:key:zA"])
  }

  @Test("should remove only the pair named and report how many rows went")
  func removesOnlyThePairNamed() async throws {
    try await store.enqueue(
      ChatDeleteOutboxRecord(ourDid: "did:key:zA", peerDid: "did:key:zB", queuedAt: 1_000))
    try await store.enqueue(
      ChatDeleteOutboxRecord(ourDid: "did:key:zA", peerDid: "did:key:zD", queuedAt: 2_000))

    let removed = try await store.remove(ourDid: "did:key:zA", peerDid: "did:key:zB")
    let again = try await store.remove(ourDid: "did:key:zA", peerDid: "did:key:zB")

    #expect((removed, again) == (1, 0))
    #expect(try await store.getAll().map(\.peerDid) == ["did:key:zD"])
  }
}
