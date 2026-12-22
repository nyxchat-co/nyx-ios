import Foundation
import NyxDomain
import NyxPersistence
import NyxSecurity
import os

/// `HiddenCodeRepository` over the `hidden_code` row and the key vault's tag.
///
/// `matches(_:)` reads the row, or a per-process random stand-in when none is stored, and always
/// makes one tag and compares it in constant time, so the work does not show whether a code is
/// set, what shape the query has or whether the guess budget is spent. Failures are counted in
/// memory by tag (the same wrong candidate again is one), and only for candidates that could be a
/// code: a digit string of the policy's length. The count and the budget end at the lock. Nothing
/// here logs.
public final class HiddenCodeRepositoryImpl: HiddenCodeRepository, AppLockCleanup {
  private static let saltBytes = 16
  private static let tagBytes = 32

  private let hiddenCodeStore: HiddenCodeStore
  private let conversationStore: ConversationStore
  private let tagger: any HiddenCodeTagger
  private let transaction: any DatabaseTransactionRunner

  /// What `matches(_:)` reads when no code is stored, so a missing row costs what a present one
  /// does.
  private let standIn: HiddenCodeRecord

  /// The tags of the wrong code-shaped candidates since the last lock.
  private let failures = OSAllocatedUnfairLock(initialState: Set<[UInt8]>())

  public init(
    hiddenCodeStore: HiddenCodeStore,
    conversationStore: ConversationStore,
    tagger: any HiddenCodeTagger,
    transaction: any DatabaseTransactionRunner
  ) {
    self.hiddenCodeStore = hiddenCodeStore
    self.conversationStore = conversationStore
    self.tagger = tagger
    self.transaction = transaction
    standIn = HiddenCodeRecord(
      salt: Data((try? SecureRandom.bytes(count: Self.saltBytes)) ?? []),
      tag: Data((try? SecureRandom.bytes(count: Self.tagBytes)) ?? []))
  }

  public func matches(_ candidate: String) async -> Bool {
    do {
      let row = try await hiddenCodeStore.get() ?? standIn
      var code = Array(candidate.utf8)
      defer { code.withUnsafeMutableBytes { $0.initializeMemory(as: UInt8.self, repeating: 0) } }
      guard var computed = tagger.hiddenCodeTag(salt: Array(row.salt), code: code) else {
        return false
      }
      defer {
        computed.withUnsafeMutableBytes { $0.initializeMemory(as: UInt8.self, repeating: 0) }
      }
      let equal = Self.constantTimeEqual(computed, Array(row.tag))
      if !equal && HiddenCodePolicy.isValid(candidate) {
        let failedTag = computed
        failures.withLock { _ = $0.insert(failedTag) }
      }
      return equal && failures.withLock { $0.count } < HiddenCodePolicy.maxFailedGuesses
    } catch {
      return false
    }
  }

  public func isSet() async throws -> Bool {
    try await hiddenCodeStore.get() != nil
  }

  public func setCode(_ code: String, hide: [String]) async throws {
    guard HiddenCodePolicy.isValid(code) else { throw HiddenCodeError.invalidCode }
    let salt = try SecureRandom.bytes(count: Self.saltBytes)
    var codeBytes = Array(code.utf8)
    let tag = tagger.hiddenCodeTag(salt: salt, code: codeBytes)
    codeBytes.withUnsafeMutableBytes { $0.initializeMemory(as: UInt8.self, repeating: 0) }
    guard let tag else { throw HiddenCodeError.keysNotHeld }
    let hiddenCodeStore = hiddenCodeStore
    let conversationStore = conversationStore
    try await transaction {
      try await hiddenCodeStore.put(HiddenCodeRecord(salt: Data(salt), tag: Data(tag)))
      if !hide.isEmpty { try await conversationStore.setHidden(ids: hide, hidden: true) }
    }
    failures.withLock { $0.removeAll() }
  }

  public func removeCode() async throws {
    let hiddenCodeStore = hiddenCodeStore
    let conversationStore = conversationStore
    try await transaction {
      try await hiddenCodeStore.clear()
      try await conversationStore.unhideAll()
    }
    failures.withLock { $0.removeAll() }
  }

  // Before the first suspension
  @MainActor public func onLocked() {
    failures.withLock { $0.removeAll() }
  }

  /// Whether `left` and `right` hold the same bytes, over every byte, so where they differ does
  /// not show in the time.
  private static func constantTimeEqual(_ left: [UInt8], _ right: [UInt8]) -> Bool {
    guard left.count == right.count else { return false }
    var difference: UInt8 = 0
    for (a, b) in zip(left, right) { difference |= a ^ b }
    return difference == 0
  }
}
