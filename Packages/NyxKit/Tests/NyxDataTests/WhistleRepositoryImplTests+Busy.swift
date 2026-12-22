import NyxDomain
import NyxProtocol
import Testing

@testable import NyxData
@testable import NyxFoundation

/// The tests of `WhistleRepositoryImplTests` on the organisation's `busy` answer.
extension WhistleRepositoryImplTests {
  private func busyJson(retryAfter: Int64? = 120) -> String {
    var body = JSONObject()
    body.put("org_id", WhistleRepositoryImplFixture.orgId)
    body.put("nonce", (try? capturedNonce()) ?? "")
    if let retryAfter { body.put("retry_after_s", retryAfter) }
    var message = JSONObject()
    message.put("id", "busy-1")
    message.put("type", "https://didcomm.org/navia-whistle/2.0/busy")
    message.put("from", WhistleRepositoryImplFixture.openerDid)
    message.put("to", JSONArray([WhistleRepositoryImplFixture.whistleDid]))
    message.put("body", body)
    return message.serialized() ?? ""
  }

  @Test("a busy answer holds the open until its wait is over, then sends it again once")
  func busyAnswerWaitsThenResendsTheOpen() async throws {
    _ = await openLocally()
    try await repository.onLinkUp(whistleDid: WhistleRepositoryImplFixture.whistleDid)
    #expect(wire.sent.count == 1)

    _ = try await repository.handleWhistleBusy(messageJson: busyJson())
    try await repository.onLinkUp(whistleDid: WhistleRepositoryImplFixture.whistleDid)

    #expect(wire.sent.count == 1)
    #expect(wire.calls.contains(.wakeAfter(WhistleRepositoryImplFixture.whistleDid)))
    let conversationId = try capturedConversation().id
    var retryAt = repository.busyRetryAt(conversationId: conversationId).makeAsyncIterator()
    #expect(await retryAt.next() != nil)

    clock.advance(by: .seconds(121))
    try await repository.onLinkUp(whistleDid: WhistleRepositoryImplFixture.whistleDid)
    try await repository.onLinkUp(whistleDid: WhistleRepositoryImplFixture.whistleDid)

    #expect(wire.sent.count == 2)
    let ids = try capturedPackedEnvelopes().map { try JSONObject(parsing: $0).optString("id") }
    #expect(ids[0] == ids[1])
  }

  @Test("the busy banner's time goes with the pending record")
  func busyWaitEndsWithThePendingRecord() async throws {
    _ = await openLocally()
    // One instance throughout: the banner's change counter lives in the repository, and
    // `repository` builds a new one on every read
    let repository = repository
    try await repository.onLinkUp(whistleDid: WhistleRepositoryImplFixture.whistleDid)
    _ = try await repository.handleWhistleBusy(messageJson: busyJson())
    let conversationId = try capturedConversation().id
    var retryAt = repository.busyRetryAt(conversationId: conversationId).makeAsyncIterator()
    #expect(await retryAt.next() != nil)

    try await repository.deletePendingWhistle(try capturedNonce())

    guard let afterDelete = await retryAt.next() else {
      Issue.record("the stream ended")
      return
    }
    #expect(afterDelete == nil)
  }

  @Test("a busy answer after the last resend names no time, as nothing will try again")
  func lastBusyAnswerNamesNoTime() async throws {
    _ = await openLocally()
    try await repository.onLinkUp(whistleDid: WhistleRepositoryImplFixture.whistleDid)
    let conversationId = try capturedConversation().id
    // Each answer waits, and the open goes out again once the wait is over, until the resends
    // are used up
    for _ in 0..<AppConstants.Whistle.busyMaxResends {
      _ = try await repository.handleWhistleBusy(messageJson: busyJson())
      var retryAt = repository.busyRetryAt(conversationId: conversationId).makeAsyncIterator()
      #expect(await retryAt.next() != nil)
      clock.advance(by: .seconds(121))
      try await repository.onLinkUp(whistleDid: WhistleRepositoryImplFixture.whistleDid)
    }

    _ = try await repository.handleWhistleBusy(messageJson: busyJson())

    var retryAt = repository.busyRetryAt(conversationId: conversationId).makeAsyncIterator()
    guard let last = await retryAt.next() else {
      Issue.record("the stream ended")
      return
    }
    #expect(last == nil)
  }

  @Test("a busy answer from anyone but the opener DID changes nothing")
  func busyAnswerFromAStrangerIsDropped() async throws {
    _ = await openLocally()
    try await repository.onLinkUp(whistleDid: WhistleRepositoryImplFixture.whistleDid)
    var forged = try JSONObject(parsing: busyJson())
    forged.put("from", WhistleRepositoryImplFixture.threadDid)

    _ = try await repository.handleWhistleBusy(messageJson: forged.serialized() ?? "")

    #expect(!wire.calls.contains(.wakeAfter(WhistleRepositoryImplFixture.whistleDid)))
  }
}
