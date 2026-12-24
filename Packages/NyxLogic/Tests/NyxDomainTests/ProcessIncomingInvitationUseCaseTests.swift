import NyxFoundation
import NyxLogicTestSupport
import NyxProtocol
import Testing

@testable import NyxDomain

/// `ProcessIncomingInvitationUseCase`: nyx-android's `ProcessIncomingInvitationUseCaseTest`.
///
/// A pairwise DID is not a secret: it travels in a QR code and through the mediator. Any INVITE
/// naming one of our DIDs would raise the accept prompt, so anyone who learned a pairwise DID
/// could summon it. These tests pin the rule that an INVITE is only surfaced when it matches a
/// pending connection *this device* minted.
///
/// Android reads the wall clock; the use case takes a fixed one here, so the TTL edges are exact.
/// The sender is proven before a frame gets here (Navia unpacks only a proven one), so no test sets
/// a sender flag.
struct ProcessIncomingInvitationUseCaseTests {
  private static let myPairwiseDid = "did:peer:2.Ez6LSbysY2xFMRpGMhb7tFTLMpeuPRaqaWM8ecxnYuo1Ubg2M"
  private static let senderDid = "did:peer:2.Ez6LSpSrLxbAhg2SHwKk7kwpsH7DM7QjMcnCPjvbaLPmPTQZ2"
  private static let nonce = "9f86d081884c7d659a2feaa0c55ad015"
  private static let now: Int64 = 1_760_000_000_000

  private let inviteRepository = FakeInviteRepository()
  private let sink = RecordingLogSink()

  private var useCase: ProcessIncomingInvitationUseCase {
    ProcessIncomingInvitationUseCase(
      inviteRepository: inviteRepository,
      clock: ManualClock(wallMillis: Self.now),
      log: NyxLog(.contacts, sink: sink, debugLevelsEnabled: true))
  }

  /// An INVITE frame.
  private func inviteMessage(
    nonce: String = Self.nonce,
    from: String = Self.senderDid,
    to: String? = Self.myPairwiseDid,
    senderName: String = "Bojana"
  ) -> String {
    inviteJson(
      nonce: nonce, from: from, to: to, senderName: senderName
    ).serialized() ?? ""
  }

  private func inviteJson(
    nonce: String = Self.nonce,
    from: String = Self.senderDid,
    to: String? = Self.myPairwiseDid,
    senderName: String = "Bojana"
  ) -> JSONObject {
    var json = JSONObject()
    json.put("id", "invite-message-id")
    json.put("type", "https://didcomm.org/navia/1.0/invite")
    json.put("from", from)
    if let to { json.put("to", JSONArray([to])) }
    var body = JSONObject()
    body.put("nonce", nonce)
    body.put("ime", senderName)
    json.put("body", body)
    return json
  }

  private func pendingConnection(
    pairwiseDid: String = Self.myPairwiseDid, createdAt: Int64 = Self.now,
    exported: Bool = false, acceptedSenderDid: String? = nil
  ) -> PendingConnection {
    PendingConnection(
      myPairwiseDid: pairwiseDid, myServerDid: "did:peer:2.Ez6LSserverDidValue", nonce: Self.nonce,
      contactName: "Bojana", createdAt: createdAt, acceptedSenderDid: acceptedSenderDid,
      acceptedSenderName: acceptedSenderDid.map { _ in "Bojana" },
      acceptedAt: acceptedSenderDid.map { _ in Self.now }, exported: exported)
  }

  private func givenPending(_ pending: PendingConnection?) {
    inviteRepository.stub { stubs in
      stubs.findPendingConnection = { nonce in nonce == Self.nonce ? pending : nil }
    }
  }

  private var lookups: Int {
    inviteRepository.calls.filter {
      if case .findPendingConnection = $0 { true } else { false }
    }.count
  }

  @Test("should accept an INVITE that matches a pending connection we created")
  func matchingInvite() async throws {
    givenPending(pendingConnection())

    let result = try await useCase(inviteMessage())

    guard case .success(let invitation) = result else {
      Issue.record("Expected success but was \(result)")
      return
    }
    #expect(invitation.inviteId == Self.nonce)
    #expect(invitation.senderDid == Self.senderDid)
    #expect(invitation.receiverDid == Self.myPairwiseDid)
    #expect(invitation.senderName == "Bojana")
    #expect(inviteRepository.calls == [.findPendingConnection(nonce: Self.nonce)])
  }

  @Test("should bound the attacker supplied sender name")
  func boundedSenderName() async throws {
    // `ime` is attacker-controlled text that gets rendered in the accept prompt.
    givenPending(pendingConnection())

    let result = try await useCase(inviteMessage(senderName: String(repeating: "n", count: 200)))

    // Truncated, not rejected: an over-long name is a display problem, not an identity problem.
    guard case .success(let invitation) = result else {
      Issue.record("Expected success but was \(result)")
      return
    }
    #expect(invitation.senderName.kotlinLength == AppConstants.Invite.maxQRNameLength)
  }

  @Test(
    "should show a safe sender name, and Unknown when none is left",
    arguments: [
      // Android's `DisplayNameSanitizer` runs on `ime` (49bc5af); its own cases are in
      // NyxProtocol. No bidi override, control or run of spaces
      ("\u{202E}Boj\u{0}ana  X", "Bojana X"),
      // Only characters that are stripped, or no name at all
      ("\u{202E}\u{200B}", "Unknown"),
      ("   ", "Unknown"),
    ])
  func senderName(sent: String, shown: String) async throws {
    givenPending(pendingConnection())

    let result = try await useCase(inviteMessage(senderName: sent))

    guard case .success(let invitation) = result else {
      Issue.record("Expected success but was \(result)")
      return
    }
    #expect(invitation.senderName == shown)
  }

  @Test("should reject an INVITE whose nonce we never issued")
  func unknownNonce() async throws {
    // The attacker knows a pairwise DID but invented the nonce.
    givenPending(nil)

    let result = try await useCase(inviteMessage())

    // Rejected without a prompt.
    #expect(result == .rejected(reason: .unknownNonce))
  }

  @Test("should reject an INVITE addressed to a DID other than the one we published")
  func didMismatch() async throws {
    // A real nonce of ours, but the INVITE names a different pairwise DID.
    givenPending(pendingConnection(pairwiseDid: "did:peer:2.EzSomeOtherPairwiseDid"))

    let result = try await useCase(inviteMessage())

    #expect(result == .rejected(reason: .didMismatch))
  }

  @Test("should reject an INVITE against a pending connection whose key is gone")
  func expired() async throws {
    // A QR code generated just over 26 hours ago.
    let expiredAt = Self.now - AppConstants.Invite.inviteKeyTTL.milliseconds - 1_000
    givenPending(pendingConnection(createdAt: expiredAt))

    let result = try await useCase(inviteMessage())

    #expect(result == .rejected(reason: .expired))
  }

  @Test("should judge a link by when its INVITE was sent, not by when this device sees it")
  func judgedByTheMediatorsTime() async throws {
    // A link made 30 hours ago, on a device that is back only now
    let hour: Int64 = 60 * 60 * 1_000
    let made = Self.now - 30 * hour
    givenPending(pendingConnection(createdAt: made))
    func sent(at time: Int64) -> String {
      var json = inviteJson()
      json.put("received_at", time)
      return json.serialized() ?? ""
    }

    // Two INVITEs reached the mediator while it still kept the link's key, one after
    for age in [20, 25] as [Int64] {
      let inTime = try await useCase(sent(at: made + age * hour))
      if case .success = inTime {} else { Issue.record("Expected success but was \(inTime)") }
    }
    let late = try await useCase(sent(at: made + 27 * hour))

    #expect(late == .rejected(reason: .expired))
  }

  @Test("should accept an INVITE against a pending connection whose key is about to go")
  func nearlyExpired() async throws {
    let nearlyExpired = Self.now - AppConstants.Invite.inviteKeyTTL.milliseconds + 60_000
    givenPending(pendingConnection(createdAt: nearlyExpired))

    let result = try await useCase(inviteMessage())

    guard case .success = result else {
      Issue.record("Expected success but was \(result)")
      return
    }
  }

  @Test("should drop a second scan of the code once the first scan's accept is on its way")
  func anotherScanAccepted() async throws {
    // The same QR code scanned again; the first scan's accept may be live already.
    var pending = pendingConnection()
    pending.acceptedSenderDid = "did:peer:2.EzFirstScanPairwiseDid"
    givenPending(pending)

    // The second scan's INVITE arrives.
    let result = try await useCase(inviteMessage())

    // No prompt for an invitation that can no longer be accepted.
    #expect(result == .rejected(reason: .anotherScanAccepted))
  }

  @Test("should still offer the INVITE whose sender the recorded accept went to")
  func sameSenderStillOffered() async throws {
    // The accept went out to this sender and is still unconfirmed.
    var pending = pendingConnection()
    pending.acceptedSenderDid = Self.senderDid
    givenPending(pending)

    let result = try await useCase(inviteMessage())

    guard case .success = result else {
      Issue.record("Expected success but was \(result)")
      return
    }
  }

  @Test("should report an error without consulting storage when the message is not an INVITE")
  func notAnInvite() async throws {
    var chat = JSONObject()
    chat.put("type", "https://didcomm.org/basicmessage/2.0/message")
    chat.put("from", Self.senderDid)

    let result = try await useCase(chat.serialized() ?? "")

    guard case .error = result else {
      Issue.record("Expected an error but was \(result)")
      return
    }
    #expect(lookups == 0)
  }

  @Test("should report an error when the INVITE has no nonce")
  func noNonce() async throws {
    let result = try await useCase(inviteMessage(nonce: ""))

    // A malformed INVITE never reaches the pending-connection lookup.
    guard case .error = result else {
      Issue.record("Expected an error but was \(result)")
      return
    }
    #expect(lookups == 0)
  }

  @Test("should report an error when the INVITE has no to field")
  func noTo() async throws {
    let result = try await useCase(inviteMessage(to: nil))

    guard case .error = result else {
      Issue.record("Expected an error but was \(result)")
      return
    }
  }

  @Test("should report an error when the INVITE has no body")
  func noBody() async throws {
    var bodyless = JSONObject()
    bodyless.put("type", "https://didcomm.org/navia/1.0/invite")
    bodyless.put("from", Self.senderDid)
    bodyless.put("to", JSONArray([Self.myPairwiseDid]))

    let result = try await useCase(bodyless.serialized() ?? "")

    guard case .error = result else {
      Issue.record("Expected an error but was \(result)")
      return
    }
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
    #expect(result == .error(message: "Failed to parse invitation: JSONError"))
    let errors = sink.messages(at: .error)
    #expect(errors == ["[RECEIVER] Parse error: JSONError"])
    #expect(errors.allSatisfy { !$0.contains("did:") && !$0.contains("frameText") })
  }

  @Test("should not read an INVITE out of a forward envelope")
  func forwardEnvelope() async throws {
    // A forward whose attachment is a well-formed, flagged INVITE that would match a pending
    // connection. The mediator unwraps forwards before delivery, so this one was built to be read
    // here, and nothing proves who wrote the attachment.
    givenPending(pendingConnection())
    var data = JSONObject()
    data.put("json", inviteJson().serialized() ?? "")
    var attachment = JSONObject()
    attachment.put("data", data)
    var next = JSONObject()
    next.put("next", Self.myPairwiseDid)
    var forward = JSONObject()
    forward.put("id", "forward-message-id")
    forward.put("type", "https://didcomm.org/routing/2.0/forward")
    forward.put("from", Self.senderDid)
    forward.put("body", next)
    forward.put("attachments", JSONArray([.object(attachment)]))

    let result = try await useCase(forward.serialized() ?? "")

    // It is not an invitation, and storage is never consulted.
    guard case .error = result else {
      Issue.record("Expected an error but was \(result)")
      return
    }
    #expect(lookups == 0)
  }

  // MARK: - A one-time word code

  private func codeConnection(requestedBy: String? = nil, declined: Bool = false)
    -> PendingConnection
  {
    var pending = pendingConnection()
    pending.kind = .code
    pending.expiresAt = Self.now + 86_400_000
    pending.requestedBy = requestedBy
    pending.declined = declined
    return pending
  }

  private func codeRequest(note: String? = "from the dating site", type: String? = nil) -> String {
    var json = inviteJson()
    var body = json.optJSONObject("body") ?? JSONObject()
    if let note { body.put("note", note) }
    json.put("body", body)
    if let type { json.put("type", type) }
    return json.serialized() ?? ""
  }

  private var recordedRequests: Int {
    inviteRepository.calls.filter {
      if case .recordCodeRequest = $0 { true } else { false }
    }.count
  }

  @Test("a code's request is shown with its note, cut to 140, and recorded, ")
  func codeRequestIsShown() async throws {
    givenPending(codeConnection())

    let result = try await useCase(codeRequest(note: String(repeating: "x", count: 300)))

    guard case .success(let invitation) = result else {
      Issue.record("Expected success but was \(result)")
      return
    }
    #expect(invitation.note?.count == 140)
    #expect(recordedRequests == 1)
  }

  @Test("a code's declined request and second requester show nothing")
  func codeRefusals() async throws {
    let cases: [(PendingConnection, String)] = [
      (codeConnection(declined: true), codeRequest()),
      (codeConnection(requestedBy: "did:peer:2.EzSomeoneElse"), codeRequest()),
    ]
    for (pending, frame) in cases {
      givenPending(pending)
      guard case .rejected = try await useCase(frame) else {
        Issue.record("Expected a rejection for \(frame)")
        continue
      }
    }
    #expect(recordedRequests == 0)
  }

  @Test("a request that loses the race to the first requester is refused after the record")
  func codeLosingTheRace() async throws {
    givenPending(codeConnection())
    inviteRepository.stub { $0.recordCodeRequest = { _ in false } }

    let result = try await useCase(codeRequest())

    guard case .rejected(let reason) = result else {
      Issue.record("Expected a rejection but was \(result)")
      return
    }
    #expect(reason == .codeAnotherRequest)
    #expect(recordedRequests == 1)
  }

  @Test("a note is kept only for a code, never for a QR invite")
  func noteOnlyForCodes() async throws {
    givenPending(pendingConnection())

    let result = try await useCase(codeRequest(note: "hello"))

    guard case .success(let invitation) = result else {
      Issue.record("Expected success but was \(result)")
      return
    }
    #expect(invitation.note == nil)
  }
}
