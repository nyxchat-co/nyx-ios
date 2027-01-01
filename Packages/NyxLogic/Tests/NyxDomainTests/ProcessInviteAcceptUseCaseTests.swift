import NyxFoundation
import NyxLogicTestSupport
import NyxProtocol
import Testing
import os

@testable import NyxDomain

/// `ProcessInviteAcceptUseCase`: nyx-android's `ProcessInviteAcceptUseCaseTest`.
///
/// This is the scanner's side of pairing: it sent an INVITE, the other device accepted, and the
/// PENDING conversation becomes ACTIVE. The peer belongs in Contacts from that moment.
///
/// The sender of an INVITE-ACCEPT is proven before the frame gets here (Navia unpacks only a
/// proven one), so no test sets a sender flag.
struct ProcessInviteAcceptUseCaseTests {
  private static let conversationId = "conversation-uuid-1"
  private static let peerDid = "did:peer:2.Ez6LSpSrLxbAhg2SHwKk7kwpsH7DM7QjMcnCPjvbaLPmPTQZ2"
  private static let myDid = "did:peer:2.Ez6LSbysY2xFMRpGMhb7tFTLMpeuPRaqaWM8ecxnYuo1Ubg2M"
  private static let nonce = "9f86d081884c7d659a2feaa0c55ad015"
  private static let firstScanId = "conversation-first-scan"
  private static let secondScanId = "conversation-second-scan"
  private static let firstScanDid =
    "did:peer:2.Ez6LSfirstScanPairwiseDid000000000000000000000000000"
  private static let secondScanDid =
    "did:peer:2.Ez6LSsecondScanPairwiseDid00000000000000000000000000"
  private static let thirdScanId = "conversation-third-scan"
  private static let thirdScanDid =
    "did:peer:2.Ez6LSthirdScanPairwiseDid000000000000000000000000000"

  private let messageRepository = FakeMessageRepository()
  private let contactRepository = FakeContactRepository()
  private let verification = FakeContactVerificationRepository()
  private let outbox = FakeControlOutboxRepository()
  private let sink = RecordingLogSink()
  private let rings = RecordingNewContactRings()

  private var useCase: ProcessInviteAcceptUseCase {
    ProcessInviteAcceptUseCase(
      messageRepository: messageRepository,
      contactRepository: contactRepository,
      contactVerification: verification,
      owePeerProfile: OwePeerProfileUseCase(
        controlOutbox: outbox, flush: FlushControlOutboxUseCase(repository: outbox)),
      newContactRings: rings,
      log: NyxLog(.contacts, sink: sink, debugLevelsEnabled: true))
  }

  // MARK: - Helpers

  private func givenPendingConversationBecomesActive(peerNameOnDevice: String = "Bojana sa posla") {
    let pending = pendingConversation(peerName: peerNameOnDevice)
    messageRepository.stub { stubs in
      stubs.findPendingDirectConversations = { peerDid in
        peerDid == Self.peerDid ? [pending] : []
      }
    }
    verification.stub { stubs in
      stubs.activateScan = { conversationId, _, _ in conversationId == Self.conversationId }
    }
  }

  private func givenPending(_ conversations: [Conversation], activates: Bool) {
    messageRepository.stub { stubs in
      stubs.findPendingDirectConversations = { peerDid in
        peerDid == Self.peerDid ? conversations : []
      }
    }
    verification.stub { stubs in stubs.activateScan = { _, _, _ in activates } }
  }

  private func pendingConversation(
    peerName: String = "Bojana sa posla",
    id: String = Self.conversationId,
    selfDid: String = Self.myDid
  ) -> Conversation {
    Conversation(
      id: id, name: nil,
      participants: [
        Participant(
          userId: selfDid, displayName: "Sara", avatarUrl: nil, role: .member, joinedAt: 0,
          isCurrentUser: true),
        Participant(
          userId: Self.peerDid, displayName: peerName, avatarUrl: nil, role: .member, joinedAt: 0,
          isCurrentUser: false),
      ],
      lastMessage: nil, unreadCount: 0, isPinned: false, createdAt: 0, updatedAt: 0,
      type: .direct, status: .pending, avatarUrl: nil)
  }

  /// An INVITE-ACCEPT frame; `to` nil leaves out the `to` header.
  private func inviteAccept(
    peerName: String = "Bojana",
    to: JSONArray? = JSONArray([Self.myDid]),
    shown: JSONValue? = nil,
    pair: [UInt8]? = nil,
    known: [UInt8]? = nil
  ) -> String {
    var json = JSONObject()
    json.put("id", "accept-message-id")
    json.put("type", "https://didcomm.org/navia/1.0/invite-accept")
    json.put("from", Self.peerDid)
    if let to { json.put("to", to) }
    var body = JSONObject()
    body.put("nonce", Self.nonce)
    body.put("ime", peerName)
    if let shown { body["shown"] = shown }
    if let pair { body.put("pair", Base64Url.encode(pair)) }
    if let known { body.put("known", Base64Url.encode(known)) }
    json.put("body", body)
    return json.serialized() ?? ""
  }

  private var upserts: [FakeContactRepository.Call] {
    contactRepository.calls.filter {
      if case .upsertDirectContact = $0 { true } else { false }
    }
  }

  private var lookups: Int {
    messageRepository.calls.filter {
      if case .findPendingDirectConversations = $0 { true } else { false }
    }.count
  }

  private var statusUpdates: [FakeContactVerificationRepository.Call] {
    verification.calls.filter {
      if case .activateScan = $0 { true } else { false }
    }
  }

  private var removals: [FakeMessageRepository.Call] {
    messageRepository.calls.filter {
      if case .removePendingDirectConversation = $0 { true } else { false }
    }
  }

  private var deletions: [FakeMessageRepository.Call] {
    messageRepository.calls.filter {
      if case .deleteConversation = $0 { true } else { false }
    }
  }

  private func upsertConversationIds() -> [String] {
    upserts.compactMap {
      if case .upsertDirectContact(let conversationId, _, _) = $0 { conversationId } else { nil }
    }
  }

  @Test(
    "should activate the row with the shown claim of the accept, true only for the boolean true")
  func activatesWithTheShownClaim() async throws {
    givenPendingConversationBecomesActive()
    let claims: [JSONValue?] = [true, nil, "true", 1]

    for shown in claims { _ = try await useCase(inviteAccept(shown: shown)) }

    #expect(
      statusUpdates.compactMap { call -> Bool? in
        if case .activateScan(_, let shown, _) = call { shown } else { nil }
      } == [true, false, false, false])
  }

  @Test(
    "should hand the new contact's ring tokens on once the chat is active, and not for a refused accept"
  )
  func givesRingTokensOnActivation() async throws {
    givenPendingConversationBecomesActive()
    _ = try await useCase(inviteAccept())

    #expect(rings.conversations == [Self.conversationId])

    givenPending([pendingConversation()], activates: false)
    _ = try await useCase(inviteAccept())

    #expect(rings.conversations == [Self.conversationId])
  }

  @Test(
    "should announce the chat once its contact is stored, after a failure to store it too",
    arguments: [false, true])
  func announcesBehindTheContact(failing: Bool) async throws {
    givenPendingConversationBecomesActive()
    let stored = OSAllocatedUnfairLock(initialState: false)
    contactRepository.stub { stubs in
      stubs.upsertDirectContact = { _, _, _ in
        stored.withLock { $0 = true }
        if failing { throw TestFailure("disk") }
      }
    }
    rings.whenTold = { stored.withLock { $0 } }

    _ = try? await useCase(inviteAccept())

    #expect(rings.conversations == [Self.conversationId])
    #expect(rings.sawStored == [true])
  }

  @Test(
    "should announce the chat of an accept that is replayed, its row active already",
    arguments: [false, true])
  func announcesAReplay(stillListed: Bool) async throws {
    // The run before ended between the activation and the announcement: the row is found as
    // pending and refused, or not found as pending at all
    givenPending(stillListed ? [pendingConversation()] : [], activates: false)
    var active = pendingConversation()
    active.status = .active
    messageRepository.stub { [active] in $0.findConversationByParticipantDid = { _ in active } }

    _ = try await useCase(inviteAccept())

    #expect(rings.conversations == [Self.conversationId])
  }

  @Test(
    "should set the default timer behind the announcement, and ahead of a merge",
    arguments: [(false, 1), (true, 0)])
  func timerBehindTheChat(mayMerge: Bool, toldBefore: Int) async throws {
    givenPendingConversationBecomesActive()
    let told = OSAllocatedUnfairLock(initialState: [Int]())
    outbox.stub { [rings] stubs in
      stubs.setChatTimer = { _, _ in
        told.withLock { $0.append(rings.conversations.count) }
        return .changed
      }
    }
    let timer = ApplyDefaultChatTimerUseCase(
      store: NewChatTimerStore(preferences: Preferences("86400")),
      setChatTimer: SetChatTimerUseCase(
        repository: outbox, flush: FlushControlOutboxUseCase(repository: outbox)))
    let useCase = ProcessInviteAcceptUseCase(
      messageRepository: messageRepository, contactRepository: contactRepository,
      contactVerification: verification, defaultTimer: timer, newContactRings: rings)

    _ = try await useCase(inviteAccept(known: mayMerge ? Self.known : nil))

    #expect(told.withLock { $0 } == [toldBefore])
  }

  // MARK: - Contacts

  @Test("should store the peer as a contact when the conversation becomes active")
  func storesContact() async throws {
    givenPendingConversationBecomesActive()

    let result = try await useCase(inviteAccept())

    guard case .success = result else {
      Issue.record("Expected success but was \(result)")
      return
    }
    let stored = upserts.compactMap {
      if case .upsertDirectContact(let conversationId, let peerDid, _) = $0 {
        "\(conversationId) \(peerDid)"
      } else {
        nil
      }
    }
    #expect(stored == ["\(Self.conversationId) \(Self.peerDid)"])
  }

  @Test("should prefer the name the user typed over the one the peer sends")
  func prefersTypedName() async throws {
    // The scanner named this person when scanning their code.
    givenPendingConversationBecomesActive(peerNameOnDevice: "Bojana sa posla")

    _ = try await useCase(inviteAccept(peerName: "Bojana"))

    // A peer cannot rename itself in someone else's contact list.
    #expect(
      upserts == [
        .upsertDirectContact(
          conversationId: Self.conversationId, peerDid: Self.peerDid, displayName: "Bojana sa posla"
        )
      ])
  }

  @Test("should fall back to the name the peer sent when the device has none")
  func fallsBackToPeerName() async throws {
    givenPendingConversationBecomesActive(peerNameOnDevice: "")

    _ = try await useCase(inviteAccept(peerName: "Bojana"))

    #expect(
      upserts == [
        .upsertDirectContact(
          conversationId: Self.conversationId, peerDid: Self.peerDid, displayName: "Bojana")
      ])
  }

  @Test("should not store a contact when the conversation was already activated")
  func alreadyActivated() async throws {
    // A duplicate INVITE-ACCEPT; the optimistic lock refuses the second one.
    givenPending([pendingConversation()], activates: false)

    let result = try await useCase(inviteAccept())

    guard case .error = result else {
      Issue.record("Expected an error but was \(result)")
      return
    }
    #expect(upserts.isEmpty)
  }

  @Test("should not store a contact when no conversation matches the sender")
  func noMatchingConversation() async throws {
    givenPending([], activates: true)

    let result = try await useCase(inviteAccept())

    guard case .error = result else {
      Issue.record("Expected an error but was \(result)")
      return
    }
    #expect(upserts.isEmpty)
  }

  @Test("should still report success when the contact cannot be stored")
  func contactStoreFails() async throws {
    // The connection is live and already announced; a contact row is a convenience.
    givenPendingConversationBecomesActive()
    contactRepository.stub { stubs in
      stubs.upsertDirectContact = { _, _, _ in throw TestFailure("database locked") }
    }

    let result = try await useCase(inviteAccept())

    guard case .success = result else {
      Issue.record("Expected success but was \(result)")
      return
    }
  }

  @Test("should ignore a message that is not an invite accept")
  func notAnInviteAccept() async throws {
    var other = JSONObject()
    other.put("id", "message-id")
    other.put("type", "https://example.org/protocols/basic/1.0/message")

    let result = try await useCase(other.serialized() ?? "")

    #expect(result == .notInviteAccept)
    #expect(upserts.isEmpty)
  }

  @Test(
    "should fail an unreadable frame by the parse error's type, with no frame text in the result or the log"
  )
  func failsAnUnreadableFrameByType() async throws {
    // Given a frame that is not JSON; the parser can quote the text it could not read
    let frame = "did:peer:2.Ez6LSframeText is not JSON"

    // When
    let result = try await useCase(frame)

    // Then the result and the log name the type only
    #expect(result == .error(message: "Failed to parse INVITE-ACCEPT: JSONError"))
    let errors = sink.messages(at: .error)
    #expect(errors == ["[SENDER] Parse error: JSONError"])
    #expect(errors.allSatisfy { !$0.contains("did:") && !$0.contains("frameText") })
  }

  @Test("should not read an INVITE-ACCEPT out of a forward envelope")
  func forwardEnvelope() async throws {
    // A forward whose attachment is a well-formed, flagged accept for a PENDING conversation. The
    // mediator unwraps forwards before delivery, so this one was built to be read here, and
    // nothing proves who wrote the attachment.
    givenPendingConversationBecomesActive()
    var data = JSONObject()
    data.put("json", inviteAccept())
    var attachment = JSONObject()
    attachment.put("data", data)
    var next = JSONObject()
    next.put("next", Self.myDid)
    var forward = JSONObject()
    forward.put("id", "forward-message-id")
    forward.put("type", "https://didcomm.org/routing/2.0/forward")
    forward.put("from", Self.peerDid)
    forward.put("body", next)
    forward.put("attachments", JSONArray([.object(attachment)]))

    let result = try await useCase(forward.serialized() ?? "")

    // It is not an accept, and no conversation or contact is touched.
    #expect(result == .notInviteAccept)
    #expect(lookups == 0)
    #expect(statusUpdates.isEmpty)
    #expect(upserts.isEmpty)
  }

  // MARK: - Binding the accept to one PENDING row

  @Test("should activate only the row whose own DID the accept is addressed to")
  func activatesAddressedRow() async throws {
    // The same QR code scanned twice: two PENDING rows for the peer, one per pairwise DID of
    // ours, and the inviter accepted the INVITE sent from the second.
    givenPending(
      [
        pendingConversation(id: Self.firstScanId, selfDid: Self.firstScanDid),
        pendingConversation(id: Self.secondScanId, selfDid: Self.secondScanDid),
      ], activates: true)

    let result = try await useCase(inviteAccept(to: JSONArray([Self.secondScanDid])))

    // The second scan's row goes ACTIVE, and only that one.
    #expect(result == .success(conversationId: Self.secondScanId, senderName: "Bojana"))
    #expect(
      statusUpdates == [.activateScan(conversationId: Self.secondScanId, shown: false, pair: nil)])
    // The first scan's row can never go live, since the inviter burned the nonce, so it goes,
    // with any message filed in it moved to the row that went live, and never through the
    // unconditional delete, which would take an ACTIVE row as well.
    #expect(
      removals == [
        .removePendingDirectConversation(Self.firstScanId, moveMessagesTo: Self.secondScanId)
      ])
    #expect(deletions.isEmpty)
    // And the contact is filed under the conversation that went live.
    #expect(upsertConversationIds() == [Self.secondScanId])
  }

  @Test("should still activate the addressed row when a sibling row cannot be removed")
  func siblingRemovalFails() async throws {
    // Two PENDING rows for the peer, and a store that fails the sibling delete.
    givenPending(
      [
        pendingConversation(id: Self.firstScanId, selfDid: Self.firstScanDid),
        pendingConversation(id: Self.secondScanId, selfDid: Self.secondScanDid),
      ], activates: true)
    messageRepository.stub { stubs in
      stubs.removePendingDirectConversation = { _, _ in throw TestFailure("database locked") }
    }

    let result = try await useCase(inviteAccept(to: JSONArray([Self.secondScanDid])))

    // The removal is best effort: the pairing is live and the contact is stored.
    #expect(result == .success(conversationId: Self.secondScanId, senderName: "Bojana"))
    #expect(upsertConversationIds() == [Self.secondScanId])
  }

  @Test("should refuse an accept addressed to a DID that is on none of the rows")
  func addressedToUnknownDid() async throws {
    // A PENDING row for the peer under a different DID of ours.
    givenPendingConversationBecomesActive()

    let result = try await useCase(inviteAccept(to: JSONArray([Self.firstScanDid])))

    // Nothing goes live and nothing is stored or removed.
    #expect(result == .error(message: "No pending conversation for this invite"))
    #expect(statusUpdates.isEmpty)
    #expect(removals.isEmpty)
    #expect(deletions.isEmpty)
    #expect(upserts.isEmpty)
  }

  @Test("should refuse an accept with no to before any lookup")
  func noTo() async throws {
    givenPendingConversationBecomesActive()

    // The header is missing, empty or blank.
    let results = [
      try await useCase(inviteAccept(to: nil)),
      try await useCase(inviteAccept(to: JSONArray())),
      try await useCase(inviteAccept(to: JSONArray([""]))),
    ]

    #expect(results.allSatisfy { $0 == .error(message: "Missing required fields") }, "\(results)")
    #expect(lookups == 0)
    #expect(statusUpdates.isEmpty)
    #expect(upserts.isEmpty)
  }

  @Test("should refuse an accept for a peer whose only conversation is already ACTIVE")
  func onlyConversationActive() async throws {
    // The lookup returns PENDING rows only, and the peer has none left.
    givenPending([], activates: true)

    let result = try await useCase(inviteAccept())

    #expect(result == .error(message: "No pending conversation for this invite"))
    #expect(statusUpdates.isEmpty)
    #expect(upserts.isEmpty)
  }

  @Test("should log a refused accept as fixed text with no DID in it")
  func refusedAcceptLog() async throws {
    givenPending([], activates: true)

    _ = try await useCase(inviteAccept())

    #expect(
      sink.messages(at: .warning) == ["[SENDER] No PENDING conversation matches this INVITE-ACCEPT"]
    )
  }

  @Test("should not remove any row when the addressed row was already activated")
  func redeliveredAccept() async throws {
    // A redelivered accept: the lookup still lists a sibling, but the CAS refuses.
    givenPending(
      [
        pendingConversation(id: Self.firstScanId, selfDid: Self.firstScanDid),
        pendingConversation(id: Self.secondScanId, selfDid: Self.secondScanDid),
      ], activates: false)

    let result = try await useCase(inviteAccept(to: JSONArray([Self.secondScanDid])))

    guard case .error = result else {
      Issue.record("Expected an error but was \(result)")
      return
    }
    #expect(removals.isEmpty)
    #expect(deletions.isEmpty)
  }

  @Test("should count only the sibling rows the repository actually removed")
  func countsRemovedSiblings() async throws {
    // Three rows for the peer. The accept is addressed to the second; the third went ACTIVE after
    // the lookup (a parallel accept for it), so the repository keeps it.
    givenPending(
      [
        pendingConversation(id: Self.firstScanId, selfDid: Self.firstScanDid),
        pendingConversation(id: Self.secondScanId, selfDid: Self.secondScanDid),
        pendingConversation(id: Self.thirdScanId, selfDid: Self.thirdScanDid),
      ], activates: true)
    messageRepository.stub { stubs in
      stubs.removePendingDirectConversation = { conversationId, moveMessagesTo in
        conversationId == Self.firstScanId && moveMessagesTo == Self.secondScanId
      }
    }

    let result = try await useCase(inviteAccept(to: JSONArray([Self.secondScanDid])))

    // The pairing still goes through, each sibling goes through the status-checked removal, and
    // the unconditional delete is never used.
    #expect(result == .success(conversationId: Self.secondScanId, senderName: "Bojana"))
    #expect(
      removals == [
        .removePendingDirectConversation(Self.firstScanId, moveMessagesTo: Self.secondScanId),
        .removePendingDirectConversation(Self.thirdScanId, moveMessagesTo: Self.secondScanId),
      ])
    #expect(deletions.isEmpty)
    #expect(upsertConversationIds() == [Self.secondScanId])
    let info = sink.messages(at: .info)
    #expect(
      info.contains("[SENDER] Removed 1 of 2 sibling PENDING conversation(s)"),
      "Expected the removed count in \(info)")
  }

  @Test("should owe our profile once the conversation is active")
  func owesProfileWhenActive() async throws {
    givenPendingConversationBecomesActive()

    _ = try await useCase(inviteAccept())

    #expect(owed == [.owePeerProfile(conversationId: Self.conversationId, handshake: true)])
  }

  @Test("should owe nothing when the conversation does not go active")
  func owesNothing() async throws {
    // A duplicate accept the optimistic lock refuses, then one that matches no row.
    givenPending([pendingConversation()], activates: false)
    _ = try await useCase(inviteAccept())
    givenPending([], activates: true)

    _ = try await useCase(inviteAccept())

    #expect(owed.isEmpty)
  }

  /// What the outbox was asked to owe, without the flush that follows on a task of its own.
  private var owed: [FakeControlOutboxRepository.Call] {
    outbox.calls.filter { $0 != .flush }
  }

  // MARK: - Cancellation

  @Test("should rethrow a cancellation while storing the contact")
  func cancelledContactStore() async throws {
    // The inbound pipeline stops while the contact row is written.
    givenPendingConversationBecomesActive()
    contactRepository.stub { stubs in
      stubs.upsertDirectContact = { _, _, _ in throw CancellationError() }
    }

    await #expect(throws: CancellationError.self) { _ = try await useCase(inviteAccept()) }
    #expect(sink.messages(at: .error).isEmpty)
  }

  // MARK: - Pair secret and recognition

  private static let pair = [UInt8](0..<32)
  private static let known = [UInt8](repeating: 9, count: KnownTags.byteCount)

  @Test("the accept's pair secret reaches the activation, and a malformed one is left out")
  func pairSecretIsKept() async throws {
    givenPendingConversationBecomesActive()

    _ = try await useCase(inviteAccept(pair: Self.pair))
    _ = try await useCase(inviteAccept(pair: [1, 2, 3]))

    #expect(
      statusUpdates == [
        .activateScan(conversationId: Self.conversationId, shown: false, pair: Self.pair),
        .activateScan(conversationId: Self.conversationId, shown: false, pair: nil),
      ])
  }

  @Test(
    "a known set that names a chat of ours folds the new chat into it, and the old chat is the answer"
  )
  func recognisedAcceptMerges() async throws {
    givenPendingConversationBecomesActive()
    verification.stub { stubs in
      stubs.recognise = { _, _, _, _ in KnownChat(conversationId: "old-chat", contactName: "Sara") }
    }

    let result = try await useCase(inviteAccept(pair: Self.pair, known: Self.known))

    #expect(result == .success(conversationId: "old-chat", senderName: "Bojana"))
    #expect(
      verification.calls.contains(
        .recognise(
          codeDid: Self.peerDid, nonce: Self.nonce, excluding: Self.conversationId,
          includingBlocked: false)))
    #expect(
      verification.calls.contains(.mergeChats(keeping: "old-chat", folding: Self.conversationId)))
  }

  @Test("a redelivered accept whose row is already active still makes its merge")
  func replayedAcceptStillMerges() async throws {
    // The process died after the row went active and before the merge: the CAS refuses now.
    givenPending([pendingConversation()], activates: false)
    let pending = pendingConversation()
    let active = Conversation(
      id: pending.id, name: nil, participants: pending.participants, lastMessage: nil,
      unreadCount: 0,
      isPinned: false, createdAt: 0, updatedAt: 0, type: .direct, status: .active, avatarUrl: nil)
    messageRepository.stub { $0.findConversationByParticipantDid = { _ in active } }
    verification.stub { stubs in
      stubs.recognise = { _, _, _, _ in KnownChat(conversationId: "old-chat", contactName: "Sara") }
    }

    let result = try await useCase(inviteAccept(known: Self.known))

    #expect(result == .success(conversationId: "old-chat", senderName: "Bojana"))
    #expect(
      verification.calls.contains(.mergeChats(keeping: "old-chat", folding: Self.conversationId)))
  }

  @Test("an accept with no known set, or one that names no chat, merges nothing")
  func unrecognisedAcceptKeepsItsChat() async throws {
    givenPendingConversationBecomesActive()

    let plain = try await useCase(inviteAccept(pair: Self.pair))
    let stranger = try await useCase(inviteAccept(pair: Self.pair, known: Self.known))

    #expect(plain == .success(conversationId: Self.conversationId, senderName: "Bojana"))
    #expect(stranger == plain)
    #expect(!verification.calls.contains { if case .mergeChats = $0 { true } else { false } })
  }

  @Test("a merge that was not done leaves the new chat as it is")
  func failedMergeKeepsTheNewChat() async throws {
    givenPendingConversationBecomesActive()
    verification.stub { stubs in
      stubs.recognise = { _, _, _, _ in KnownChat(conversationId: "old-chat", contactName: "Sara") }
      stubs.mergeChats = { _, _ in false }
    }

    let result = try await useCase(inviteAccept(known: Self.known))

    #expect(result == .success(conversationId: Self.conversationId, senderName: "Bojana"))
  }
}

private final class RecordingNewContactRings: NewContactRings {
  private let recorded = OSAllocatedUnfairLock(initialState: [String]())

  private let observer = OSAllocatedUnfairLock<(@Sendable () -> Bool)?>(initialState: nil)
  private let seen = OSAllocatedUnfairLock(initialState: [Bool]())

  var conversations: [String] { recorded.withLock { $0 } }

  /// What `whenTold` answered each time a chat was announced.
  var sawStored: [Bool] { seen.withLock { $0 } }

  var whenTold: (@Sendable () -> Bool)? {
    get { observer.withLock { $0 } }
    set { observer.withLock { $0 = newValue } }
  }

  func contactActive(conversationId: String) async {
    recorded.withLock { $0.append(conversationId) }
    if let answer = whenTold?() { seen.withLock { $0.append(answer) } }
  }
}
