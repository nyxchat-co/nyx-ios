import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxData

/// What a send does with the chat's disappearing-messages setting: ported from nyx-android's
/// `MessageRepositoryImplOutboxTest` (the timer in the body, the lifetime stamped on a retry, the
/// lifetime of a stored message) and `MessageRepositoryImplRecipientDeliveryTest` (a consumed
/// view-once message). The resend of a row whose clock runs goes beyond Android's: it keeps its
/// own lifetime on the wire (`docs/parity.md`, "Disappearing messages").
@Suite(.timeLimit(.minutes(1)))
struct MessageRepositoryImplLifetimeSendTests {
  static let directId = "direct-conversation-1"
  static let messageId = "message-uuid-1"
  static let ourDid = "did:key:zOurPairwise000000000"
  static let bobDid = "did:key:zBobPairwise000000000"
  static let content = "zdravo"

  let harness: MessageHarness
  let wire = OSAllocatedUnfairLock(initialState: [String]())

  init() async throws {
    harness = try MessageHarness(wallMillis: 5_000)
    let wire = wire
    harness.navia.answer { pack in "\(pack.id)>\(pack.to)" }
    harness.socket.stub {
      $0.sendRouted = { routed in wire.withLock { $0.append(routed.frame) } }
    }
    try await givenChat(.direct)
  }

  private var repository: MessageRepositoryImpl { harness.repository }

  private func givenChat(_ type: ConversationType) async throws {
    try await harness.db.insert(
      conversationRecord(
        id: Self.directId, type: type, name: "Bob",
        participants: [
          participant(Self.ourDid, "Alice", isCurrentUser: true),
          participant(Self.bobDid, "Bob", isCurrentUser: false),
        ]))
  }

  private func givenSetting(secs: Int, rev: Int64) async throws {
    #expect(
      try await harness.db.conversations.updateDisappear(
        conversationId: Self.directId, secs: secs, rev: rev, expectedSecs: 0, expectedRev: 0) == 1)
  }

  private func row(
    status: MessageStatus, ttlSecs: Int? = nil, expiresAt: Int64? = nil, viewOnce: Bool = false,
    content: String = content
  ) -> Message {
    var stored = message(
      Self.messageId, in: Self.directId, from: Self.ourDid, content: content, at: 1_000,
      status: status)
    stored.ttlSecs = ttlSecs
    stored.expiresAt = expiresAt
    stored.viewOnce = viewOnce
    return stored
  }

  /// The body of the one chat message packed, as an object.
  private func packedBody() throws -> JSONObject {
    let pack = try #require(harness.navia.chatPacks.first)
    #expect(harness.navia.chatPacks.count == 1)
    return try #require(pack.envelope.optJSONObject("body"))
  }

  private func storedTtl() async throws -> Int? {
    try await harness.db.messages.getMessageById(Self.messageId)?.ttlSecs
  }

  // MARK: - The timer in the body

  @Test("should carry the chat timer in the body once the chat has had one")
  func carriesTheTimer() async throws {
    try await harness.db.store(row(status: .failed))
    try await givenSetting(secs: 3_600, rev: 2)

    _ = try await repository.resendMessage(messageId: Self.messageId)

    let body = try packedBody()
    #expect(body.optString("text") == Self.content)
    #expect(body.optJSONObject("timer")?.optLong("secs") == 3_600)
    #expect(body.optJSONObject("timer")?.optLong("rev") == 2)
  }

  @Test("should carry a timer that is off, so the peer learns the chat turned it off")
  func carriesAnOffTimer() async throws {
    try await harness.db.store(row(status: .failed))
    try await givenSetting(secs: 0, rev: 3)

    _ = try await repository.resendMessage(messageId: Self.messageId)

    #expect(try packedBody().optJSONObject("timer")?.optLong("secs") == 0)
  }

  @Test("should carry no timer before the chat has had one")
  func carriesNoTimerBeforeTheFirstChange() async throws {
    try await harness.db.store(row(status: .failed))

    _ = try await repository.resendMessage(messageId: Self.messageId)

    let pack = try #require(harness.navia.chatPacks.first)
    #expect(pack.body == Self.content)
  }

  @Test("should stamp the row with the lifetime of the timer a retry carries")
  func stampsTheRetry() async throws {
    // The row was stored under another setting: the retry goes out with the chat's setting of now
    try await harness.db.store(row(status: .failed, ttlSecs: 300))
    try await givenSetting(secs: 3_600, rev: 2)

    _ = try await repository.resendMessage(messageId: Self.messageId)

    #expect(try await storedTtl() == 3_600)
  }

  @Test("should stamp the row with no lifetime when the retry carries a timer that is off")
  func stampsNoLifetimeForAnOffTimer() async throws {
    try await harness.db.store(row(status: .failed, ttlSecs: 300))
    try await givenSetting(secs: 0, rev: 3)

    _ = try await repository.resendMessage(messageId: Self.messageId)

    #expect(try await storedTtl() == nil)
    #expect(try packedBody().optJSONObject("timer")?.optLong("secs") == 0)
  }

  @Test("should not carry a timer for a whistle thread whatever its row holds")
  func carriesNoTimerInAWhistle() async throws {
    try await harness.db.execute("DELETE FROM conversations")
    try await givenChat(.whistle)
    harness.whistleWire.carry(Self.ourDid, up: true)
    try await givenSetting(secs: 3_600, rev: 2)
    try await harness.db.store(row(status: .failed))

    _ = try await repository.resendMessage(messageId: Self.messageId)

    let pack = try #require(harness.whistleChatSends.first)
    #expect(pack.body == Self.content)
    #expect(!pack.envelope.has("timer"))
  }

  // MARK: - A row whose clock runs

  @Test("should send an older message under the lifetime its clock runs on, not the chat's now")
  func resendKeepsTheLifetimeOfARunningClock() async throws {
    // Given a message sent under 5 minutes, whose clock runs, and a chat since set to 1 hour
    try await harness.db.store(row(status: .sent, ttlSecs: 300, expiresAt: 9_000))
    try await givenSetting(secs: 3_600, rev: 3)

    // When the peer's ratchet is reset and it is sent again
    try await repository.resendUndelivered(
      ourDid: Self.ourDid, peerDid: Self.bobDid, haveUntil: nil)

    // Then the copy runs the clock ours does, below the revision a peer holds the setting at, and
    // the row is what it was
    let timer = try #require(try packedBody().optJSONObject("timer"))
    #expect(timer.optLong("secs") == 300)
    #expect(timer.optLong("rev") == 2)
    #expect(try await storedTtl() == 300)
    #expect(
      try await harness.db.messages.getMessageById(Self.messageId)?.expiresAt == 9_000)
  }

  @Test("should send an older message that was sent with no lifetime as off, below the setting")
  func resendOfAnUntimedRowAfterTheChatTurnedTimed() async throws {
    // Given a message sent with no lifetime, so it runs no clock, and a chat set to 1 hour
    try await harness.db.store(row(status: .sent))
    try await givenSetting(secs: 3_600, rev: 2)

    try await repository.resendUndelivered(
      ourDid: Self.ourDid, peerDid: Self.bobDid, haveUntil: nil)

    let timer = try #require(try packedBody().optJSONObject("timer"))
    #expect(timer.optLong("secs") == 0)
    #expect(timer.optLong("rev") == 1)
    #expect(try await storedTtl() == nil)
  }

  @Test(
    "should carry the chat's off timer on an older message that runs no clock while the chat is off"
  )
  func resendOfAnUntimedRowWhileTheChatIsOff() async throws {
    try await harness.db.store(row(status: .sent))
    try await givenSetting(secs: 0, rev: 3)

    try await repository.resendUndelivered(
      ourDid: Self.ourDid, peerDid: Self.bobDid, haveUntil: nil)

    let timer = try #require(try packedBody().optJSONObject("timer"))
    #expect(timer.optLong("secs") == 0)
    #expect(timer.optLong("rev") == 3)
    #expect(try await storedTtl() == nil)
  }

  @Test("should send an older message that no revision can sit below with no timer")
  func resendWithNoRevisionBelow() async throws {
    try await harness.db.store(row(status: .sent, ttlSecs: 300, expiresAt: 9_000))
    try await givenSetting(secs: 3_600, rev: 1)

    try await repository.resendUndelivered(
      ourDid: Self.ourDid, peerDid: Self.bobDid, haveUntil: nil)

    let pack = try #require(harness.navia.chatPacks.first)
    #expect(pack.body == Self.content)
    #expect(try await storedTtl() == 300)
  }

  @Test("should carry the chat's own timer on an older message whose lifetime is the setting")
  func resendOfARowOnTheSetting() async throws {
    try await harness.db.store(row(status: .sent, ttlSecs: 3_600, expiresAt: 9_000))
    try await givenSetting(secs: 3_600, rev: 3)

    try await repository.resendUndelivered(
      ourDid: Self.ourDid, peerDid: Self.bobDid, haveUntil: nil)

    let timer = try #require(try packedBody().optJSONObject("timer"))
    #expect(timer.optLong("secs") == 3_600)
    #expect(timer.optLong("rev") == 3)
  }

  // MARK: - The lifetime of a stored message

  @Test("should store a sent message with the lifetime of its chat")
  func storesTheLifetimeOfTheChat() async throws {
    try await givenSetting(secs: 3_600, rev: 1)

    _ = try await repository.sendMessage(row(status: .sending))

    let stored = try #require(try await harness.db.messages.getMessageById(Self.messageId))
    #expect(stored.ttlSecs == 3_600)
    // Its clock starts when the mediator takes it
    #expect(stored.expiresAt == nil || stored.status == MessageStatus.sent.rawValue)
  }

  @Test("should give a message sent while the timer is off no lifetime")
  func storesNoLifetimeWhileOff() async throws {
    try await givenSetting(secs: 0, rev: 4)

    _ = try await repository.sendMessage(row(status: .sending))

    #expect(try await storedTtl() == nil)
  }

  @Test("should give a message in a whistle thread no lifetime")
  func storesNoLifetimeInAWhistle() async throws {
    try await harness.db.execute("DELETE FROM conversations")
    try await givenChat(.whistle)
    try await givenSetting(secs: 3_600, rev: 1)

    _ = try await repository.sendMessage(row(status: .sending))

    #expect(try await storedTtl() == nil)
  }

  // MARK: - A consumed view-once message

  @Test("should leave a consumed view-once message out of the resend after a ratchet reset")
  func consumedViewOnceIsNotResent() async throws {
    // Given a view-once message whose item is gone: no item, a blank text
    try await harness.db.store(row(status: .sent, viewOnce: true, content: ""))

    // When the peer's ratchet resets
    try await repository.resendUndelivered(
      ourDid: Self.ourDid, peerDid: Self.bobDid, haveUntil: nil)

    // Then no blank copy goes out under the message's id
    #expect(wire.withLock { $0 }.isEmpty)
    #expect(harness.navia.packs.isEmpty)
    #expect(try await harness.db.status(of: Self.messageId) == MessageStatus.sent.rawValue)
  }
}
