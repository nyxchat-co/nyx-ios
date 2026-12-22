import CryptoKit
import Foundation
import NyxDomain
import NyxTestSupport
import Testing

@testable import NyxData
@testable import NyxPersistence

/// A tagger over a fixed key, which holds no keys while `locked`: the key vault's tag without the
/// vault.
private final class FixedKeyTagger: HiddenCodeTagger, @unchecked Sendable {
  private let lock = NSLock()
  private var isLocked = false

  var locked: Bool {
    get { lock.withLock { isLocked } }
    set { lock.withLock { isLocked = newValue } }
  }

  func hiddenCodeTag(salt: [UInt8], code: [UInt8]) -> [UInt8]? {
    guard !locked else { return nil }
    let key = SymmetricKey(data: Array("fixed-test-key".utf8))
    return Array(HMAC<SHA256>.authenticationCode(for: salt + code, using: key))
  }
}

/// `HiddenCodeRepositoryImpl` over a real database: nyx-android's `HiddenCodeRepositoryImplTest`.
/// The code is set and checked, a wrong code-shaped guess is counted by its tag, and 20 distinct
/// wrong guesses end the budget until the lock.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct HiddenCodeRepositoryImplTests {
  private let db: TestDatabase
  private let tagger = FixedKeyTagger()
  private let repository: HiddenCodeRepositoryImpl

  init() throws {
    db = try TestDatabase()
    repository = HiddenCodeRepositoryImpl(
      hiddenCodeStore: db.hiddenCodes, conversationStore: db.conversations, tagger: tagger,
      transaction: GRDBTransactionRunner(database: db.database))
  }

  private func conversation(_ id: String, hidden: Bool = false) -> ConversationRecord {
    ConversationRecord(
      id: id, displayName: id, participants: "[]", unreadCount: 0, isPinned: false,
      timestamp: 1, type: "DIRECT", status: "ACTIVE", orgId: nil, logoUrl: nil,
      isHidden: hidden)
  }

  // MARK: Set and check

  @Test("no code is set on a new database, and nothing matches")
  func nothingSet() async throws {
    #expect(try await !repository.isSet())
    #expect(await !repository.matches("4829"))
    #expect(await !repository.matches(""))
  }

  @Test("a code that is set matches itself and nothing else")
  func setThenMatch() async throws {
    try await repository.setCode("4829", hide: [])

    #expect(try await repository.isSet())
    #expect(await repository.matches("4829"))
    #expect(await !repository.matches("4830"))
    #expect(await !repository.matches("482"))
    #expect(await !repository.matches(" 4829"))
  }

  @Test("the row holds a 16 byte salt and a 32 byte tag, and not the code")
  func rowShape() async throws {
    try await repository.setCode("4829", hide: [])

    let row = try #require(try await db.hiddenCodes.get())
    #expect(row.salt.count == 16)
    #expect(row.tag.count == 32)
    #expect(row.tag != Data("4829".utf8))
    #expect(row.tag != row.salt)
  }

  @Test("setting the same code twice stores another salt and so another tag")
  func saltIsFresh() async throws {
    try await repository.setCode("4829", hide: [])
    let first = try #require(try await db.hiddenCodes.get())
    try await repository.setCode("4829", hide: [])
    let second = try #require(try await db.hiddenCodes.get())

    #expect(first.salt != second.salt)
    #expect(first.tag != second.tag)
    #expect(await repository.matches("4829"))
  }

  @Test("a new code replaces the old one")
  func replaced() async throws {
    try await repository.setCode("4829", hide: [])
    try await repository.setCode("90210", hide: [])

    #expect(await !repository.matches("4829"))
    #expect(await repository.matches("90210"))
  }

  @Test("a code that is not four to eight digits is refused, and nothing is written")
  func invalidCodeRefused() async throws {
    for code in ["", "123", "123456789", "12a4", "12 34", "١٢٣٤"] {
      await #expect(throws: HiddenCodeError.invalidCode) {
        try await repository.setCode(code, hide: ["c1"])
      }
    }

    #expect(try await !repository.isSet())
  }

  @Test("no code is set when the data keys are not held")
  func keysNotHeld() async throws {
    tagger.locked = true

    await #expect(throws: HiddenCodeError.keysNotHeld) {
      try await repository.setCode("4829", hide: ["c1"])
    }

    #expect(try await !repository.isSet())
  }

  @Test("nothing matches while the data keys are not held, whichever code is stored")
  func lockedMatchesNothing() async throws {
    try await repository.setCode("4829", hide: [])
    tagger.locked = true

    #expect(await !repository.matches("4829"))
  }

  // MARK: The first hide

  @Test("the code and the first hide are one transaction, and only the given rows hide")
  func codeAndHideTogether() async throws {
    try await db.insert(conversation("c1"), conversation("c2"), conversation("c3"))

    try await repository.setCode("4829", hide: ["c1", "c3"])

    let hidden = try await first(db.conversations.observeHiddenConversations())
    #expect(Set((hidden ?? []).map(\.id)) == ["c1", "c3"])
    #expect(try await repository.isSet())
  }

  @Test("a failed hide leaves no code behind")
  func failedHideRollsBack() async throws {
    try await db.database.write { db in
      try db.execute(
        sql: """
          CREATE TRIGGER refuse_hide BEFORE UPDATE OF is_hidden ON conversations
          BEGIN SELECT RAISE(ABORT, 'no'); END
          """)
    }
    try await db.insert(conversation("c1"))

    await #expect(throws: (any Error).self) {
      try await repository.setCode("4829", hide: ["c1"])
    }

    #expect(try await !repository.isSet())
    #expect(try await first(db.conversations.observeHiddenConversations())?.isEmpty == true)
  }

  @Test("removing the code clears it and brings every hidden chat back")
  func removeUnhidesAll() async throws {
    try await db.insert(conversation("c1"), conversation("c2"), conversation("c3"))
    try await repository.setCode("4829", hide: ["c1", "c3"])

    try await repository.removeCode()

    #expect(try await !repository.isSet())
    #expect(await !repository.matches("4829"))
    #expect(try await first(db.conversations.observeHiddenConversations())?.isEmpty == true)
  }

  // MARK: The guess budget

  /// The wrong candidates of the budget: distinct four-digit strings that are not `4829`.
  private func wrongGuesses(_ count: Int) -> [String] {
    (0..<count).map { String(format: "%04d", 1000 + $0) }
  }

  @Test("19 wrong guesses leave the right code working, and the 20th ends the budget")
  func budgetEnds() async throws {
    try await repository.setCode("4829", hide: [])

    for guess in wrongGuesses(19) { _ = await repository.matches(guess) }
    #expect(await repository.matches("4829"))

    _ = await repository.matches(wrongGuesses(20)[19])
    #expect(await !repository.matches("4829"))
  }

  @Test("the same wrong guess again counts once")
  func sameGuessCountsOnce() async throws {
    try await repository.setCode("4829", hide: [])

    for _ in 0..<50 { _ = await repository.matches("1111") }

    #expect(await repository.matches("4829"))
  }

  @Test("a candidate that cannot be a code costs nothing from the budget")
  func nonCodesAreNotCounted() async throws {
    try await repository.setCode("4829", hide: [])

    for index in 0..<50 { _ = await repository.matches("word\(index)") }
    for index in 0..<50 { _ = await repository.matches("\(index)") }

    #expect(await repository.matches("4829"))
  }

  @Test("the lock gives the budget back")
  func lockResetsBudget() async throws {
    try await repository.setCode("4829", hide: [])
    for guess in wrongGuesses(25) { _ = await repository.matches(guess) }
    #expect(await !repository.matches("4829"))

    repository.onLocked()

    #expect(await repository.matches("4829"))
  }

  @Test("a new code gives the budget back too")
  func newCodeResetsBudget() async throws {
    try await repository.setCode("4829", hide: [])
    for guess in wrongGuesses(25) { _ = await repository.matches(guess) }

    try await repository.setCode("5555", hide: [])

    #expect(await repository.matches("5555"))
  }

  @Test("a spent budget refuses the right code, but a missing row stays a plain miss")
  func spentBudgetWithNoRow() async throws {
    for guess in wrongGuesses(30) { _ = await repository.matches(guess) }

    #expect(await !repository.matches("4829"))
    #expect(try await !repository.isSet())
  }
}
