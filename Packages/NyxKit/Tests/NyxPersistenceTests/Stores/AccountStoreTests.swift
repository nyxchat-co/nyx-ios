import Foundation
import Testing

@testable import NyxPersistence

/// The one row of `account`, on a real SQLCipher database.
@Suite(.timeLimit(.minutes(1)))
struct AccountStoreTests {
  private let storage: StoreDatabase
  private let store: AccountStore

  init() throws {
    storage = try StoreDatabase()
    store = storage.account
  }

  @Test("nothing is stored on a new database")
  func emptyByDefault() async throws {
    #expect(try await store.get() == nil)
  }

  @Test("each column is set on its own, and the table keeps one row")
  func columnsAreIndependent() async throws {
    try await store.setDisplayName("Ana")
    try await store.setMediatorDid("did:peer:2.Ez")
    try await store.setAvatar("avatar-1")
    try await store.setNameRev(1_764_930_000_000)
    try await store.setDisplayName("Bob")

    #expect(
      try await store.get()
        == AccountRecord(
          displayName: "Bob", avatar: "avatar-1", mediatorDid: "did:peer:2.Ez",
          nameRev: 1_764_930_000_000))
    let rows = try await storage.database.read { db in try count(db, "account") }
    #expect(rows == 1)
  }

  @Test("the wake padding seed is made once and every later call gets it back")
  func wakePadSeedIsStable() async throws {
    let first = try await store.wakePadSeed()
    try await store.setDisplayName("Ana")
    let second = try await store.wakePadSeed()

    #expect(first.count == 32)
    #expect(first == second)
    #expect(try await store.get()?.displayName == "Ana")
  }

  @Test("a nil mediator DID removes it and leaves the profile")
  func clearingTheMediatorDid() async throws {
    try await store.setDisplayName("Ana")
    try await store.setMediatorDid("did:peer:2.Ez")

    try await store.setMediatorDid(nil)

    #expect(try await store.get() == AccountRecord(displayName: "Ana"))
  }

  @Test("a read or a write while the database is closed throws, as before the PIN")
  func closedDatabase() async throws {
    try await store.setDisplayName("Ana")
    await storage.database.closeForLock()

    await #expect(throws: NyxDatabaseError.closed) { try await store.get() }
    await #expect(throws: NyxDatabaseError.closed) { try await store.setDisplayName("Eve") }
  }

  @Test("the description names no value")
  func descriptionIsBlank() {
    let row = AccountRecord(displayName: "Ana", avatar: "a", mediatorDid: "did:peer:2.Ez")

    #expect(row.description == "AccountRecord()")
    #expect(!"\(row)".contains("Ana"))
  }
}
