import NyxFoundation
import NyxLogicTestSupport
import NyxProtocol
import Testing

@testable import NyxDomain

/// `IncomingWhistleMessageHandler`: which messages reach the whistle repository. nyx-android's
/// `IncomingWhistleMessageHandlerTest`.
///
/// The WebSocket layer fans every unpacked message out to every handler, so "ignores everything
/// else" is the common case and has to be silent and cheap. The one that would hurt is the
/// reverse: a whistle accept that never reaches the repository leaves the conversation PENDING
/// forever with nothing for the user to retry.
///
/// An accept also replays the `delivered` receipts held for its thread DID, after the repository
/// has bound that DID; what the replay applies is `IncomingDeliveredReceiptHandler`'s business and
/// pinned in its own test. Android mocks that handler; here it is the real one, holding a receipt
/// for the thread DID, and a replay shows as its lookup of that DID.
///
/// The sender of an accept or close is proven before the frame gets here (Navia unpacks only a
/// proven one), so no test sets a sender flag.
///
/// An accept that bound the thread and a close that ended it go to `IncomingNotifier` as a whistle
/// message (`docs/protocols/push.md`, "What a woken app does"); a redelivered or refused one does
/// not, and neither does one for a muted whistle.
@Suite(.timeLimit(.minutes(1)))
struct IncomingWhistleMessageHandlerTests {
  private static let threadDid = "did:peer:2.Ez6LSthread"
  private static let openerDid = "did:peer:2.Ez6LSopener"
  private static let accept = "https://didcomm.org/navia-whistle/2.0/accept"
  private static let oldAccept = "https://didcomm.org/navia-whistle/1.0/accept"
  private static let busy = "https://didcomm.org/navia-whistle/2.0/busy"
  private static let close = "https://didcomm.org/navia-whistle/1.0/close"
  private static let rebind = "https://didcomm.org/navia-whistle/2.0/thread-rebind"

  private let whistleRepository = FakeWhistleRepository()
  private let messageRepository = FakeMessageRepository()
  private let deferredReceipts = DeferredReceipts()
  private let incomingNotifier = RecordingIncomingNotifier()
  private let logSink = RecordingLogSink()
  private let handler: IncomingWhistleMessageHandler

  init() {
    // A receipt the gateway's redelivery brought before the accept, so a replay has work to do.
    deferredReceipts.defer(Self.threadDid, ids: ["open-text-1"])
    handler = IncomingWhistleMessageHandler(
      whistleRepository: whistleRepository,
      deliveredReceiptHandler: IncomingDeliveredReceiptHandler(
        messageRepository: messageRepository,
        groupRepository: FakeGroupRepository(),
        deferredReceipts: deferredReceipts,
        log: RecordingLogSink().log(.chat)),
      incomingNotifier: incomingNotifier,
      log: logSink.log(.whistles))
  }

  @Test("should route a whistle accept to the repository verbatim")
  func routesAccept() async throws {
    // Given
    let message = message(Self.accept)

    // When
    try await handler.handleMessage(message)

    // Then the whole envelope goes through: the repository needs `from`, `to` and the body
    #expect(whistleRepository.calls == [.handleWhistleAccept(messageJson: message)])
  }

  @Test("should route a whistle busy answer to the repository verbatim, and notify nobody")
  func routesBusy() async throws {
    let message = message(Self.busy)

    try await handler.handleMessage(message)

    #expect(whistleRepository.calls == [.handleWhistleBusy(messageJson: message)])
  }

  @Test("should route a whistle close to the repository verbatim")
  func routesClose() async throws {
    // Given
    let message = message(Self.close)

    // When
    try await handler.handleMessage(message)

    // Then
    #expect(whistleRepository.calls == [.handleWhistleClose(messageJson: message)])
  }

  @Test("should route a thread-rebind to the repository verbatim")
  func routesRebind() async throws {
    // Given
    let message = message(Self.rebind)

    // When
    try await handler.handleMessage(message)

    // Then the whole envelope goes through: the repository needs the channel, `from`, `to` and the
    // body
    #expect(whistleRepository.calls == [.handleWhistleRebind(messageJson: message)])
  }

  @Test("should replay receipts held for the new thread DID after the repository handled a rebind")
  func replaysAfterTheRebind() async throws {
    // Given a rebind naming the new DID, whose receipts the gateway's resend may have brought
    // before the participant pointed at it
    let timeline = Timeline()
    whistleRepository.stub { stubs in
      stubs.handleWhistleRebind = { _ in
        timeline.record("rebind")
        return .unchanged
      }
    }
    messageRepository.stub { stubs in
      stubs.findConversationByParticipantDid = { did in
        timeline.record("replay \(did)")
        return nil
      }
    }

    // When
    try await handler.handleMessage(message(Self.rebind))

    // Then the replay runs once the participant is moved, so the new DID resolves
    #expect(timeline.events == ["rebind", "replay \(Self.threadDid)"])
  }

  @Test("should notify nobody of a rebind, whatever the repository says")
  func rebindNotifiesNobody() async throws {
    // Given a repository that wrongly reports an applied result: a rebind changes nothing the
    // source sees, so its handling has no notification path at all
    whistleRepository.stub {
      $0.handleWhistleRebind = { _ in .applied(isMuted: false, isHidden: false) }
    }

    // When
    try await handler.handleMessage(message(Self.rebind))

    // Then
    #expect(incomingNotifier.kinds.isEmpty)
  }

  @Test("should replay nothing when the rebind names no thread DID")
  func rebindWithoutThreadDid() async throws {
    // Given a rebind the repository drops for having no thread_did
    var json = try JSONObject(parsing: message(Self.rebind))
    var body = try #require(json.optJSONObject("body"))
    body.remove("thread_did")
    json.put("body", body)
    let message = try #require(json.serialized())

    // When
    try await handler.handleMessage(message)

    // Then
    #expect(whistleRepository.calls == [.handleWhistleRebind(messageJson: message)])
    #expect(replays.isEmpty)
    #expect(deferredReceipts.size == 1)
  }

  @Test("should keep the held receipts and rethrow when handling a rebind fails")
  func failedRebind() async throws {
    // Given a rebind whose handling throws, with text naming the new DID
    whistleRepository.stub { stubs in
      stubs.handleWhistleRebind = { _ in throw TestFailure("no row for \(Self.threadDid)") }
    }

    // When - the journal keeps the frame and runs it again
    await #expect(throws: TestFailure.self) {
      try await handler.handleMessage(message(Self.rebind))
    }

    // Then the failure is logged by type only, and the receipts were not replayed
    let errors = logSink.messages(at: .error)
    #expect(errors == ["Exception while handling an incoming whistle message: TestFailure"])
    #expect(replays.isEmpty)
    #expect(deferredReceipts.size == 1)
  }

  @Test("should ignore a 1.0 accept")
  func ignoresOldAccept() async throws {
    // Given the old accept type, which a clean break leaves unrouted
    try await handler.handleMessage(message(Self.oldAccept))

    // Then it reaches neither the repository nor the receipt replay
    #expect(whistleRepository.calls.isEmpty)
    #expect(replays.isEmpty)
    #expect(deferredReceipts.size == 1)
  }

  @Test("should replay receipts held for the thread DID after the repository handled the accept")
  func replaysAfterTheAccept() async throws {
    // Given an accept naming the thread DID, whose receipt redelivery may have brought first
    let message = message(Self.accept)
    let timeline = Timeline()
    whistleRepository.stub { stubs in
      stubs.handleWhistleAccept = { _ in
        timeline.record("accept")
        return .unchanged
      }
    }
    messageRepository.stub { stubs in
      stubs.findConversationByParticipantDid = { did in
        timeline.record("replay \(did)")
        return nil
      }
    }

    // When
    try await handler.handleMessage(message)

    // Then the replay runs once the rebind is in, so the thread DID resolves
    #expect(timeline.events == ["accept", "replay \(Self.threadDid)"])
  }

  @Test("should notify the whistle kind once the accept bound the thread")
  func notifiesAccept() async throws {
    // Given
    let message = message(Self.accept)
    whistleRepository.stub {
      $0.handleWhistleAccept = { _ in .applied(isMuted: false, isHidden: false) }
    }

    // When
    try await handler.handleMessage(message)

    // Then
    #expect(incomingNotifier.kinds == [.whistle])
  }

  @Test("should notify the whistle kind once the organisation closed the thread")
  func notifiesClose() async throws {
    // Given
    let message = message(Self.close)
    whistleRepository.stub {
      $0.handleWhistleClose = { _ in .applied(isMuted: false, isHidden: false) }
    }

    // When
    try await handler.handleMessage(message)

    // Then
    #expect(incomingNotifier.kinds == [.whistle])
  }

  @Test("should notify a hidden whistle's accept and close as a chat, never as a whistle")
  func notifiesHiddenAsChat() async throws {
    // Given
    whistleRepository.stub {
      $0.handleWhistleAccept = { _ in .applied(isMuted: false, isHidden: true) }
      $0.handleWhistleClose = { _ in .applied(isMuted: false, isHidden: true) }
    }

    // When
    try await handler.handleMessage(message(Self.accept))
    try await handler.handleMessage(message(Self.close))

    // Then
    #expect(incomingNotifier.kinds == [.chat, .chat])
  }

  @Test("should not notify for a hidden whistle that is muted")
  func mutedHidden() async throws {
    // Given
    whistleRepository.stub {
      $0.handleWhistleAccept = { _ in .applied(isMuted: true, isHidden: true) }
    }

    // When
    try await handler.handleMessage(message(Self.accept))

    // Then
    #expect(incomingNotifier.kinds.isEmpty)
  }

  @Test("should not notify for an accept of a muted whistle")
  func mutedAccept() async throws {
    // Given - the source muted the pending whistle on the Whistles tab, and its accept binds the
    // thread
    let message = message(Self.accept)
    whistleRepository.stub {
      $0.handleWhistleAccept = { _ in .applied(isMuted: true, isHidden: false) }
    }

    // When
    try await handler.handleMessage(message)

    // Then - silent, as a reply in that thread would be; the held receipts are replayed all the
    // same
    #expect(incomingNotifier.kinds.isEmpty)
    #expect(replays == [Self.threadDid])
  }

  @Test("should not notify for a close of a muted whistle")
  func mutedClose() async throws {
    // Given - a muted thread, closed by the organisation with a note
    let message = message(Self.close)
    whistleRepository.stub {
      $0.handleWhistleClose = { _ in .applied(isMuted: true, isHidden: false) }
    }

    // When
    try await handler.handleMessage(message)

    // Then
    #expect(incomingNotifier.kinds.isEmpty)
  }

  @Test("should not notify for an accept or close the repository left without effect")
  func noEffect() async throws {
    // Given - a redelivery, an unknown nonce, a thread that is already closed (the fake's default)

    // When
    try await handler.handleMessage(message(Self.accept))
    try await handler.handleMessage(message(Self.close))

    // Then - and the held receipts are replayed all the same
    #expect(incomingNotifier.kinds.isEmpty)
    #expect(replays == [Self.threadDid])
  }

  @Test("should leave held receipts alone when the organisation closes the thread")
  func closeReplaysNothing() async throws {
    // When
    try await handler.handleMessage(message(Self.close))

    // Then only an accept binds a DID, so only an accept replays
    #expect(replays.isEmpty)
    #expect(deferredReceipts.size == 1)
  }

  @Test("should replay nothing when the accept names no thread DID")
  func acceptWithoutThreadDid() async throws {
    // Given an accept the repository drops for having no thread_did
    var json = try JSONObject(parsing: message(Self.accept))
    var body = try #require(json.optJSONObject("body"))
    body.remove("thread_did")
    json.put("body", body)
    let message = try #require(json.serialized())

    // When
    try await handler.handleMessage(message)

    // Then
    #expect(whistleRepository.calls == [.handleWhistleAccept(messageJson: message)])
    #expect(replays.isEmpty)
    #expect(deferredReceipts.size == 1)
  }

  @Test("should stay silent for a frame that is not a whistle message")
  func otherFrame() async throws {
    // Given the common case: another handler's frame
    try await handler.handleMessage(
      message("https://example.org/protocols/basic/1.0/message"))

    // Then nothing is logged for it
    #expect(whistleRepository.calls.isEmpty)
    #expect(replays.isEmpty)
    #expect(logSink.messages(at: .warning).isEmpty)
  }

  @Test("should ignore an ordinary chat message")
  func chatMessage() async throws {
    // Given the type every accepted whistle uses for its actual conversation
    try await handler.handleMessage(message("https://example.org/protocols/basic/1.0/message"))

    // Then
    #expect(whistleRepository.calls.isEmpty)
    #expect(replays.isEmpty)
  }

  @Test("should ignore the whistle open it sent itself")
  func ownOpen() async throws {
    // Given a redelivery or loopback of our own open, which has no receiver-side handling
    try await handler.handleMessage(message("https://didcomm.org/navia-whistle/1.0/open"))

    // Then
    #expect(whistleRepository.calls.isEmpty)
  }

  @Test("should ignore an invite or group message")
  func inviteOrGroup() async throws {
    // Given
    try await handler.handleMessage(message("https://didcomm.org/navia/1.0/invite"))
    try await handler.handleMessage(message("https://didcomm.org/navia/1.0/group-invite"))

    // Then
    #expect(whistleRepository.calls.isEmpty)
  }

  @Test("should ignore a message with no type")
  func noType() async throws {
    // Given
    var json = JSONObject()
    json.put("id", "x")
    try await handler.handleMessage(json.serialized() ?? "")

    // Then
    #expect(whistleRepository.calls.isEmpty)
  }

  @Test(
    "no log line of a failed accept carries a DID, the failure's text or a throwable, and the failure is rethrown"
  )
  func noLogLineOfAFailedAccept() async throws {
    // Given an accept whose handling throws with text naming the thread DID
    let message = message(Self.accept)
    whistleRepository.stub { stubs in
      stubs.handleWhistleAccept = { _ in throw TestFailure("no row for \(Self.threadDid)") }
    }

    // When - the journal keeps the frame and runs it again
    await #expect(throws: TestFailure.self) { try await handler.handleMessage(message) }

    // Then the failure is logged by type only
    let errors = logSink.messages(at: .error)
    #expect(errors == ["Exception while handling an incoming whistle message: TestFailure"])
    #expect(errors.allSatisfy { !$0.contains("did:") && !$0.contains("no row for") })
  }

  @Test("should survive a message that is not readable JSON")
  func notJson() async throws {
    // Given a frame the unpack step produced but that is not an envelope
    try await handler.handleMessage("not json at all")

    // Then no crash reaches the WebSocket dispatcher, which would take the other handlers down
    #expect(whistleRepository.calls.isEmpty)
  }

  // MARK: iOS additions

  @Test("should let a cancellation through")
  func cancellationThrough() async {
    whistleRepository.stub { $0.handleWhistleAccept = { _ in throw CancellationError() } }

    await #expect(throws: CancellationError.self) {
      try await handler.handleMessage(message(Self.accept))
    }
    #expect(deferredReceipts.size == 1)
  }

  // MARK: Fixtures

  /// The DIDs the receipt handler looked up while replaying, in order.
  private var replays: [String] {
    messageRepository.calls.compactMap { call in
      if case .findConversationByParticipantDid(let did) = call { did } else { nil }
    }
  }

  /// A frame.
  private func message(_ type: String) -> String {
    var json = JSONObject()
    json.put("id", "message-id")
    json.put("type", type)
    json.put("from", Self.openerDid)
    json.put("to", JSONArray(["did:peer:2.Ez6LSwhistle"]))
    json["body"] = ["org_id": "org_demo_news", "thread_did": .string(Self.threadDid)]
    return json.serialized() ?? ""
  }
}
