import NyxFoundation
import NyxLogicTestSupport
import Testing
import os

@testable import NyxDomain

/// What `IncomingInvitationHandler` does for each kind of incoming message: nyx-android's
/// `IncomingInvitationHandlerTest`.
///
/// The handler tries INVITE-ACCEPT first and INVITE second. A solicited INVITE is stored through
/// `InviteRepository` before the handler returns, which is what lets the frame be ACKed and the
/// invitation survive the process dying; the accept sheet reads the stored row. A connection
/// announcement and a notification go out only for what this run changed, so a replayed frame does
/// not notify twice. A recording fake stands in for the UI.
///
/// A solicited INVITE and an applied INVITE-ACCEPT also go to `IncomingNotifier` as a connection
/// (`docs/protocols/push.md`, "What a woken app does", decision C), which shows "New connection"
/// while the app is not in the foreground.
///
/// The two use cases are stubbed as closures, where Android mocks them.
@Suite(.timeLimit(.minutes(1)))
struct IncomingInvitationHandlerTests {
  private static let message = "{\"type\":\"https://didcomm.org/navia/1.0/invite\"}"

  private static let invitation = ConnectionInvitation(
    inviteId: "invite-1", senderName: "Alice", senderDid: "did:peer:alice",
    receiverDid: "did:peer:me", timestamp: 1_000)

  private let prompter = RecordingInvitationPrompter()
  private let incomingNotifier = RecordingIncomingNotifier()
  private let invites = FakeInviteRepository()
  private let acceptResults = OSAllocatedUnfairLock<ProcessInviteAcceptUseCase.Result>(
    initialState: .notInviteAccept)
  private let inviteResults = OSAllocatedUnfairLock<ProcessIncomingInvitationUseCase.Result>(
    initialState: .error(message: "not stubbed"))
  private let acceptCalls = OSAllocatedUnfairLock<[String]>(initialState: [])
  private let inviteCalls = OSAllocatedUnfairLock<[String]>(initialState: [])
  private let flushes = OSAllocatedUnfairLock(initialState: 0)

  private func handler() -> IncomingInvitationHandler {
    let acceptResults = acceptResults
    let inviteResults = inviteResults
    let acceptCalls = acceptCalls
    let inviteCalls = inviteCalls
    let flushes = flushes
    return IncomingInvitationHandler(
      processIncomingInvitation: { message in
        inviteCalls.withLock { $0.append(message) }
        return inviteResults.withLock { $0 }
      },
      processInviteAccept: { message in
        acceptCalls.withLock { $0.append(message) }
        return acceptResults.withLock { $0 }
      },
      inviteRepository: invites,
      invitationPrompter: prompter,
      incomingNotifier: incomingNotifier,
      flushControlOutbox: { flushes.withLock { $0 += 1 } },
      log: NyxLog(.contacts, sink: RecordingLogSink(), debugLevelsEnabled: true))
  }

  private func given(
    accept: ProcessInviteAcceptUseCase.Result,
    invite: ProcessIncomingInvitationUseCase.Result = .error(message: "not stubbed")
  ) {
    acceptResults.withLock { $0 = accept }
    inviteResults.withLock { $0 = invite }
  }

  @Test("accepted INVITE-ACCEPT announces the connection and stores nothing")
  func acceptAnnounces() async throws {
    given(accept: .success(conversationId: "conversation-1", senderName: "Bob"))

    try await handler().handleMessage(Self.message)

    #expect(prompter.announcements == 1)
    #expect(invites.pendingInvitations.isEmpty)
    #expect(inviteCalls.withLock { $0 }.isEmpty)
  }

  @Test("solicited INVITE is stored for the accept sheet before handleMessage returns")
  func solicitedInviteIsStored() async throws {
    given(accept: .notInviteAccept, invite: .success(Self.invitation))

    try await handler().handleMessage(Self.message)

    // The row is the prompt: nothing else has to run for the user to be asked after the PIN.
    #expect(invites.pendingInvitations == [Self.invitation])
    #expect(prompter.announcements == 0)
    #expect(inviteCalls.withLock { $0 } == [Self.message])
  }

  @Test("an applied INVITE-ACCEPT flushes the control outbox from a task of its own")
  func acceptFlushesTheOutbox() async throws {
    given(accept: .success(conversationId: "conversation-1", senderName: "Bob"))

    try await handler().handleMessage(Self.message)

    while flushes.withLock({ $0 }) == 0 { await Task.yield() }
  }

  @Test("unsolicited INVITE stores nothing")
  func unsolicitedInviteStoresNothing() async throws {
    given(accept: .notInviteAccept, invite: .rejected(reason: .unknownNonce))

    try await handler().handleMessage(Self.message)

    expectSilent()
  }

  @Test("a message that is neither INVITE nor INVITE-ACCEPT stores nothing")
  func otherMessageStoresNothing() async throws {
    // The most common case: an ordinary chat frame reaching the handler.
    given(accept: .notInviteAccept, invite: .error(message: "Not an INVITE message"))

    try await handler().handleMessage(Self.message)

    expectSilent()
  }

  @Test("INVITE-ACCEPT error stops before INVITE parsing")
  func acceptErrorStops() async throws {
    given(accept: .error(message: "Conversation not found"))

    try await handler().handleMessage(Self.message)

    expectSilent()
    #expect(inviteCalls.withLock { $0 }.isEmpty)
  }

  @Test("INVITE-ACCEPT is applied before handleMessage returns")
  func acceptAppliedInline() async throws {
    // The inbound pipeline dispatches the next frame as soon as this returns, and the inviter's
    // first chat message follows its accept.
    given(accept: .success(conversationId: "conversation-1", senderName: "Bob"))

    try await handler().handleMessage(Self.message)

    // The conversation is already ACTIVE and its leftover rows gone, so the next frame is routed
    // against the final state.
    #expect(acceptCalls.withLock { $0 } == [Self.message])
    #expect(prompter.announcements == 1)
  }

  @Test("accepted INVITE-ACCEPT notifies a new connection")
  func acceptNotifies() async throws {
    given(accept: .success(conversationId: "conversation-1", senderName: "Bob"))

    try await handler().handleMessage(Self.message)

    #expect(incomingNotifier.kinds == [.connection])
  }

  @Test("solicited INVITE notifies a new connection once it is stored")
  func solicitedInviteNotifies() async throws {
    given(accept: .notInviteAccept, invite: .success(Self.invitation))
    let invites = invites
    let notifier = incomingNotifier
    // After the row is stored, never before: a notification for an invitation that was not kept
    // would lead to nothing.
    invites.stub {
      $0.storePendingInvitation = { _ in
        #expect(notifier.kinds.isEmpty)
        return true
      }
    }

    try await handler().handleMessage(Self.message)

    #expect(incomingNotifier.kinds == [.connection])
  }

  @Test("a replayed INVITE finds its row and notifies nobody a second time")
  func replayedInviteNotifiesOnce() async throws {
    given(accept: .notInviteAccept, invite: .success(Self.invitation))

    try await handler().handleMessage(Self.message)
    try await handler().handleMessage(Self.message)

    #expect(invites.pendingInvitations == [Self.invitation])
    #expect(incomingNotifier.kinds == [.connection])
  }

  @Test("a store failure is rethrown, so the journal keeps the frame and sends no ACK")
  func storeFailureKeepsTheFrame() async throws {
    given(accept: .notInviteAccept, invite: .success(Self.invitation))
    invites.stub { $0.storePendingInvitation = { _ in throw TestFailure("disk") } }

    await #expect(throws: TestFailure.self) {
      try await handler().handleMessage(Self.message)
    }

    #expect(incomingNotifier.kinds.isEmpty)
  }

  @Test("nothing but an applied accept or a stored INVITE notifies")
  func nothingElseNotifies() async throws {
    // An unsolicited INVITE, a failed accept and a frame that is neither.
    let outcomes: [(ProcessInviteAcceptUseCase.Result, ProcessIncomingInvitationUseCase.Result)] = [
      (.notInviteAccept, .rejected(reason: .unknownNonce)),
      (.error(message: "Conversation not found"), .error(message: "unused")),
      (.notInviteAccept, .error(message: "Not an INVITE message")),
    ]

    for (accept, invite) in outcomes {
      given(accept: accept, invite: invite)
      try await handler().handleMessage(Self.message)
    }

    #expect(incomingNotifier.kinds.isEmpty)
  }

  private func expectSilent(sourceLocation: SourceLocation = #_sourceLocation) {
    #expect(invites.pendingInvitations.isEmpty, sourceLocation: sourceLocation)
    #expect(prompter.announcements == 0, sourceLocation: sourceLocation)
    #expect(incomingNotifier.kinds.isEmpty, sourceLocation: sourceLocation)
  }
}
