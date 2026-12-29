import NyxFoundation
import NyxLogicTestSupport
import NyxProtocol
import Testing
import os

@testable import NyxDomain

/// `IncomingGroupMessageHandler`, the parse-and-validate side of the group protocol: nyx-android's
/// `IncomingGroupMessageHandlerTest`.
///
/// Each test drives the handler with a wire-shaped JSON message and checks what reaches the
/// repository. The names in these bodies are attacker-controlled, so what the handler must *not* do
/// (act on a group we never joined, trust an unmatched nonce) matters as much as what it does.
///
/// The sender of an invite, an accept, a roster, a leave and a removal is proven before the frame
/// gets here (Navia unpacks only a proven one), so no test sets a sender flag.
///
/// The repository's writes answer an `AppResult` and do not throw on iOS, where Android's mock can
/// throw from them. A cancellation there is the caller's, while the write waits; an ordinary
/// failure that leaves the handler unhandled comes from `validateInviteAccept`, its one throwing
/// read on the way.
@Suite(.timeLimit(.minutes(1)))
struct IncomingGroupMessageHandlerTests {
  static let typeGroupInvite = "https://didcomm.org/navia/1.0/group-invite"
  static let typeGroupInviteAccept = "https://didcomm.org/navia/1.0/group-invite-accept"
  static let typeGroupMembers = "https://didcomm.org/navia/1.0/group-members"
  static let typeGroupLeave = "https://didcomm.org/navia/1.0/group-leave"
  static let typeGroupRemove = "https://didcomm.org/navia/1.0/group-remove"
  static let creatorGroupDid = "did:key:zCreatorGroup00000000"

  static let groupId = "group-uuid-1"
  static let inviterPairwiseDid = "did:key:zInviterPairwise00000"
  static let inviterGroupDid = "did:key:zInviterGroup00000000"
  static let accepterGroupDid = "did:key:zAccepterGroup0000000"
  static let accepterPairwiseDid = "did:key:zAccepterPairwise0000"
  static let ourPairwiseDid = "did:key:zOurPairwise000000000"
  static let leaverGroupDid = "did:key:zLeaverGroup000000000"
  static let nonce = "nonce-bb1"

  let groupRepository = FakeGroupRepository()
  let sink = RecordingLogSink()
  let pendingFrames = RecordingPendingGroupFrames()
  let messageDeletion = FakeMessageDeletionRepository()

  var handler: IncomingGroupMessageHandler { handler(logging: sink) }

  func handler(
    logging sink: RecordingLogSink, flushGroupQueue: (@Sendable (String) async -> Void)? = nil
  ) -> IncomingGroupMessageHandler {
    IncomingGroupMessageHandler(
      groupRepository: groupRepository,
      pendingFrames: pendingFrames, messageDeletion: messageDeletion,
      flushGroupQueue: flushGroupQueue,
      clock: ManualClock(wallMillis: 1_760_000_000_000),
      log: NyxLog(.groups, sink: sink, debugLevelsEnabled: true))
  }

  // MARK: - Recorded calls

  var storedInvites: [IncomingGroupInvite] {
    groupRepository.calls.compactMap {
      if case .storeIncomingInvite(let invite) = $0 { invite } else { nil }
    }
  }

  private var acceptsMarked: [FakeGroupRepository.Call] {
    groupRepository.calls.filter {
      if case .markInviteAccepted = $0 { true } else { false }
    }
  }

  private var broadcasts: [FakeGroupRepository.Call] {
    groupRepository.calls.filter {
      if case .broadcastMemberList = $0 { true } else { false }
    }
  }

  private var validations: [FakeGroupRepository.Call] {
    groupRepository.calls.filter {
      if case .validateInviteAccept = $0 { true } else { false }
    }
  }

  var memberUpdates: [FakeGroupRepository.Call] {
    groupRepository.calls.filter {
      if case .updateGroupMembers = $0 { true } else { false }
    }
  }

  var leavesRecorded: [FakeGroupRepository.Call] {
    groupRepository.calls.filter {
      if case .recordMemberLeft = $0 { true } else { false }
    }
  }

  var removalsRecorded: [FakeGroupRepository.Call] {
    groupRepository.calls.filter {
      if case .recordMemberRemoved = $0 { true } else { false }
    }
  }

  private func marked(accepterName: String, accepterPairwiseDid: String?)
    -> FakeGroupRepository.Call
  {
    .markInviteAccepted(
      nonce: Self.nonce, accepterGroupDid: Self.accepterGroupDid, accepterName: accepterName,
      accepterPairwiseDid: accepterPairwiseDid)
  }

  // MARK: - Stubs

  private func givenInvitesStored() {
    groupRepository.stub { stubs in stubs.storeIncomingInvite = { _ in .success(()) } }
  }

  private func givenAccept(
    _ outcome: AppResult<GroupInviteAcceptOutcome> = .success(.joined),
    broadcast: AppResult<GroupFanOutResult> = .success(GroupFanOutResult(sent: 1, queued: 0))
  ) {
    let invite = pendingInvite()
    groupRepository.stub { stubs in
      stubs.validateInviteAccept = { nonce, groupId in
        nonce == Self.nonce && groupId == Self.groupId ? invite : nil
      }
      stubs.markInviteAccepted = { _, _, _, _ in outcome }
      stubs.broadcastMemberList = { _ in broadcast }
    }
  }

  private func givenMembersUpdated() {
    groupRepository.stub { stubs in stubs.updateGroupMembers = { _, _, _ in .success(()) } }
  }

  // MARK: - group-invite

  @Test("should store group name and inviter name when group-invite arrives")
  func storesInvite() async throws {
    givenInvitesStored()

    let handled = try await handler.handleMessage(
      groupInviteMessage(groupName: "Projekat", inviterName: "Alice"))

    #expect(handled)
    let stored = try #require(storedInvites.first)
    #expect(storedInvites.count == 1)
    #expect(stored.groupId == Self.groupId)
    #expect(stored.groupName == "Projekat")
    #expect(stored.inviterName == "Alice")
    #expect(stored.inviterGroupDid == Self.inviterGroupDid)
    #expect(stored.inviterPairwiseDid == Self.inviterPairwiseDid)
    #expect(stored.nonce == Self.nonce)
    #expect(stored.inviteePairwiseDid == Self.ourPairwiseDid)
    // The inviter's keys ride along for the session the accept starts
    #expect(stored.bundle == FakeNaviaRepository.testBundle)
  }

  @Test("should ignore a group-invite that carries no ratchet bundle")
  func inviteWithoutBundle() async throws {
    // No keys: no session could start from the accept
    givenInvitesStored()

    _ = try await handler.handleMessage(
      groupInviteMessage(groupName: "Projekat", inviterName: "Alice", withBundle: false))

    #expect(storedInvites.isEmpty)
  }

  @Test("should store blank names when group-invite omits them")
  func storesBlankNames() async throws {
    // A peer that sends only the required fields.
    givenInvitesStored()
    var body = JSONObject()
    body.put("group_id", Self.groupId)
    body.put("did", Self.inviterGroupDid)
    body.put("nonce", Self.nonce)
    body.put("rk", FakeNaviaRepository.testBundle.encoded())
    var message = JSONObject()
    message.put("id", "msg-1")
    message.put("type", Self.typeGroupInvite)
    message.put("from", Self.inviterPairwiseDid)
    message.put("body", body)

    _ = try await handler.handleMessage(message.serialized() ?? "")

    // The invite is still stored: the repository resolves the inviter name locally.
    let stored = try #require(storedInvites.first)
    #expect(stored.groupName == "")
    #expect(stored.inviterName == "")
    // And an inviter that names nobody as the invitee leaves it nil, never blank.
    #expect(stored.inviteePairwiseDid == nil)
  }

  @Test("should pass on the creator an invite names, and none when it names none")
  func passesCreator() async throws {
    givenInvitesStored()

    _ = try await handler.handleMessage(
      groupInviteMessage(
        groupName: "Projekat", inviterName: "Alice", adminDid: Self.creatorGroupDid))
    _ = try await handler.handleMessage(
      groupInviteMessage(groupName: "Projekat", inviterName: "Alice", adminDid: ""))
    _ = try await handler.handleMessage(
      groupInviteMessage(groupName: "Projekat", inviterName: "Alice"))

    #expect(storedInvites.map(\.adminDid) == [Self.creatorGroupDid, nil, nil])
  }

  @Test(
    "should pass on the timer an invite carries, read as a message's with a bound on its revision")
  func passesTimer() async throws {
    givenInvitesStored()
    func timer(_ secs: Int64, _ rev: Int64) -> JSONValue {
      .object(JSONObject(["secs": .integer(secs), "rev": .integer(rev)]))
    }

    for member in [
      timer(86_400, 3),
      timer(86_400, ChatTimerCodec.maxInviteRev),
      timer(86_400, ChatTimerCodec.maxInviteRev + 1),
      timer(5, 2),
      .object(JSONObject(["secs": .string("60"), "rev": .integer(1)])),
      .integer(7),
    ] {
      _ = try await handler.handleMessage(
        groupInviteMessage(groupName: "Projekat", inviterName: "Alice", timer: member))
    }
    _ = try await handler.handleMessage(
      groupInviteMessage(groupName: "Projekat", inviterName: "Alice"))

    #expect(
      storedInvites.map(\.timer) == [
        ChatTimer(secs: 86_400, rev: 3),
        ChatTimer(secs: 86_400, rev: ChatTimerCodec.maxInviteRev),
        nil,
        ChatTimer(secs: ChatTimerCodec.minSecs, rev: 2),
        nil,
        nil,
        nil,
      ])
  }

  @Test("should ignore group-invite missing required fields")
  func inviteMissingFields() async throws {
    // An invite with no nonce: nothing could validate the eventual accept.
    var body = JSONObject()
    body.put("group_id", Self.groupId)
    body.put("did", Self.inviterGroupDid)
    var message = JSONObject()
    message.put("type", Self.typeGroupInvite)
    message.put("from", Self.inviterPairwiseDid)
    message.put("body", body)

    _ = try await handler.handleMessage(message.serialized() ?? "")

    #expect(storedInvites.isEmpty)
  }

  @Test("should not log an invite as stored when the repository may have dropped it")
  func inviteLogClaimsNoOutcome() async throws {
    // The repository answers success, which it also does for an invite it drops (a duplicate, a
    // stranger, a group DID already in use).
    givenInvitesStored()

    _ = try await handler.handleMessage(
      groupInviteMessage(groupName: "Projekat", inviterName: "Alice"))

    // The handler claims neither outcome; the repository logs which one it was.
    let lines = sink.entries.map(\.message)
    #expect(lines.allSatisfy { !$0.contains("stored") }, "\(lines)")
    #expect(lines.contains("Group invite processed"))
  }

  // MARK: - group-invite-accept

  @Test("should add member and broadcast list when accept matches a pending invite")
  func acceptAddsMember() async throws {
    givenAccept()

    let handled = try await handler.handleMessage(groupInviteAcceptMessage(accepterName: "Bobo"))

    #expect(handled)
    #expect(
      acceptsMarked == [marked(accepterName: "Bobo", accepterPairwiseDid: Self.accepterPairwiseDid)]
    )
    #expect(broadcasts == [.broadcastMemberList(groupId: Self.groupId)])
  }

  @Test(
    "should send what the group held before it releases the frames, member added or listed",
    arguments: [GroupInviteAcceptOutcome.joined, .alreadyMember])
  func acceptFlushesTheGroupQueue(outcome: GroupInviteAcceptOutcome) async throws {
    givenAccept(.success(outcome))
    let pendingFrames = pendingFrames
    // Each flush, with how many releases ran before it
    let flushed = OSAllocatedUnfairLock(initialState: [(String, Int)]())

    _ = try await handler(
      logging: sink,
      flushGroupQueue: { id in
        let releases = pendingFrames.released.count
        flushed.withLock { $0.append((id, releases)) }
      }
    )
    .handleMessage(groupInviteAcceptMessage(accepterName: "Bobo"))

    #expect(flushed.withLock { $0.map(\.0) } == [Self.groupId])
    #expect(flushed.withLock { $0.map(\.1) } == [0])
    #expect(pendingFrames.released == [Self.groupId])
  }

  @Test(
    "should release the frames kept for the group once an accept adds the member, not when it fails",
    arguments: [
      (
        AppResult<GroupInviteAcceptOutcome>.success(.joined),
        [IncomingGroupMessageHandlerTests.groupId]
      ),
      (.success(.alreadyMember), [IncomingGroupMessageHandlerTests.groupId]),
      (.error(.databaseError(message: "database locked")), []),
    ])
  func acceptReleasesKeptFrames(
    outcome: AppResult<GroupInviteAcceptOutcome>, released: [String]
  ) async throws {
    givenAccept(outcome)

    _ = try? await handler.handleMessage(groupInviteAcceptMessage(accepterName: "Bobo"))

    #expect(pendingFrames.released == released)
  }

  @Test("should finish the accept when the roster could only be queued")
  func acceptRosterQueued() async throws {
    // The socket is down, so the roster waits in the outbox for every member.
    givenAccept(broadcast: .success(GroupFanOutResult(sent: 0, queued: 2)))

    let handled = try await handler.handleMessage(groupInviteAcceptMessage(accepterName: "Bobo"))

    // The accept is done: the reconnect sweep owns the roster from here.
    #expect(handled)
    #expect(broadcasts == [.broadcastMemberList(groupId: Self.groupId)])

    // And the shortfall is logged as counts alone, with no DID in it.
    let warnings = sink.messages(at: .warning)
    #expect(warnings == ["Roster sent to 0 member(s); 2 queued for the next connection"])
    #expect(warnings.allSatisfy { !$0.contains("did:") }, "Expected no DID in \(warnings)")
  }

  @Test("should finish the accept when the roster broadcast fails")
  func acceptRosterFails() async throws {
    givenAccept(broadcast: .error(.databaseError(message: "database locked")))

    let handled = try await handler.handleMessage(groupInviteAcceptMessage(accepterName: "Bobo"))

    // The member stays added: the roster was queued with the member row, so a failed delivery here
    // is the sweep's to retry, not a reason to fail the accept.
    #expect(handled)
    #expect(broadcasts == [.broadcastMemberList(groupId: Self.groupId)])

    // And the failure is logged by type only.
    let errors = sink.messages(at: .error)
    #expect(
      errors.contains { $0.contains("DatabaseError") && !$0.contains("database locked") },
      "Expected the failure logged by type, got \(errors)")
  }

  @Test("a refused accept or roster is logged by the refusal's type")
  func refusedAcceptOrRosterIsLoggedByType() async throws {
    // Given an accept whose invite was already settled, and a roster from a sender the repository
    // does not count as a member
    givenAccept(.error(GroupFailure.inviteNotPending.appError))
    groupRepository.stub { stubs in
      stubs.updateGroupMembers = { _, _, _ in .error(GroupFailure.senderNotGroupMember.appError) }
    }

    // When
    _ = try await handler.handleMessage(groupInviteAcceptMessage(accepterName: "Bobo"))
    _ = try await handler.handleMessage(
      groupMembersMessage(groupId: Self.groupId, members: [("Alice", Self.inviterGroupDid)]))

    // Then the type says what happened
    let errors = sink.messages(at: .error)
    #expect(errors.contains("Failed to process accept: InviteNotPending"), "\(errors)")
    #expect(errors.contains("Failed to update group members: SenderNotGroupMember"), "\(errors)")
  }

  @Test("should release the frames kept for the group once its roster is applied, and not before")
  func releasesKeptFramesAfterRoster() async throws {
    // Given a roster the repository refuses, then one it applies
    groupRepository.stub { stubs in
      stubs.updateGroupMembers = { _, _, _ in .error(GroupFailure.senderNotGroupMember.appError) }
    }
    _ = try? await handler.handleMessage(
      groupMembersMessage(groupId: Self.groupId, members: [("Alice", Self.inviterGroupDid)]))
    #expect(pendingFrames.released.isEmpty)

    // When
    givenMembersUpdated()
    _ = try await handler.handleMessage(
      groupMembersMessage(groupId: Self.groupId, members: [("Alice", Self.inviterGroupDid)]))

    // Then
    #expect(pendingFrames.released == [Self.groupId])
  }

  @Test(
    "a roster the repository fails to apply is logged by type only, with no DID and no throwable, and rethrown so the journal keeps the frame"
  )
  func rosterFailureIsLoggedByType() async throws {
    // Given the roster's write fails with text naming a DID
    groupRepository.stub { stubs in
      stubs.updateGroupMembers = { _, _, _ in
        .error(.databaseError(message: "UNIQUE failed for \(Self.inviterGroupDid)"))
      }
    }

    // When
    await #expect(throws: AppError.self) {
      _ = try await handler.handleMessage(
        groupMembersMessage(groupId: Self.groupId, members: [("Alice", Self.inviterGroupDid)]))
    }

    // Then
    let errors = sink.messages(at: .error)
    #expect(errors.contains("Failed to update group members: DatabaseError"), "\(errors)")
    #expect(errors.allSatisfy { !$0.contains("did:") && !$0.contains("UNIQUE") }, "\(errors)")
  }

  @Test(
    "an invite the repository fails to store is logged by type only, with no DID and no throwable, and rethrown so the journal keeps the frame"
  )
  func inviteStoreFailureIsLoggedByType() async throws {
    // Given the invite's write fails with text naming a DID
    groupRepository.stub { stubs in
      stubs.storeIncomingInvite = { _ in
        .error(.databaseError(message: "UNIQUE failed for \(Self.inviterGroupDid)"))
      }
    }

    // When
    await #expect(throws: AppError.self) {
      _ = try await handler.handleMessage(
        groupInviteMessage(groupName: "Projekat", inviterName: "Alice"))
    }

    // Then
    let errors = sink.messages(at: .error)
    #expect(errors.contains("Failed to store group invite: DatabaseError"), "\(errors)")
    #expect(errors.allSatisfy { !$0.contains("did:") && !$0.contains("UNIQUE") }, "\(errors)")
  }

  @Test("should send no roster when the accept came from a member the group already lists")
  func acceptFromExistingMember() async throws {
    // The accepter's group DID is already a member: their device joined through someone else and
    // answered our invite from the DID it has (docs/protocols/groups.md, "Creating and joining").
    givenAccept(.success(.alreadyMember))

    let handled = try await handler.handleMessage(groupInviteAcceptMessage(accepterName: "Dave"))

    // The invite is settled through the repository, and the group, which has not changed, is sent
    // no roster.
    #expect(handled)
    #expect(
      acceptsMarked == [marked(accepterName: "Dave", accepterPairwiseDid: Self.accepterPairwiseDid)]
    )
    #expect(broadcasts.isEmpty)
  }

  @Test("should release the frames kept for the group only after the roster went out")
  func acceptReleasesAfterTheBroadcast() async throws {
    givenAccept()
    let frames = pendingFrames
    let releasedAtBroadcast = OSAllocatedUnfairLock<[String]?>(initialState: nil)
    groupRepository.stub { stubs in
      stubs.broadcastMemberList = { _ in
        releasedAtBroadcast.withLock { $0 = frames.released }
        return .success(GroupFanOutResult(sent: 1, queued: 0))
      }
    }

    _ = try await handler.handleMessage(groupInviteAcceptMessage(accepterName: "Bobo"))

    #expect(releasedAtBroadcast.withLock { $0 } == [])
    #expect(pendingFrames.released == [Self.groupId])
  }

  @Test("should release the kept frames again on a repeat of an accept whose invite is settled")
  func repeatedAcceptReleases() async throws {
    // The first run may have stopped before its release: the invite is no longer open, the sender
    // is a member
    groupRepository.stub { stubs in stubs.validateInviteAccept = { _, _ in nil } }

    _ = try await handler.handleMessage(groupInviteAcceptMessage(accepterName: "Bobo"))

    #expect(pendingFrames.released == [Self.groupId])
    #expect(acceptsMarked.isEmpty)
    #expect(broadcasts.isEmpty)
  }

  @Test("should not broadcast a roster when the accept could not be recorded, and keep the frame")
  func acceptNotRecorded() async throws {
    // The member row could not be written.
    givenAccept(.error(.databaseError(message: "database locked")))

    // A database error may clear, so the journal runs the accept again
    await #expect(throws: AppError.self) {
      _ = try await handler.handleMessage(groupInviteAcceptMessage(accepterName: "Bobo"))
    }

    // Nobody is told about a member this device never recorded.
    #expect(broadcasts.isEmpty)
  }

  @Test("should settle an accept the repository refuses, which no retry changes")
  func acceptRefusedIsSettled() async throws {
    givenAccept(.error(GroupFailure.inviteNotPending.appError))

    let handled = try await handler.handleMessage(groupInviteAcceptMessage(accepterName: "Bobo"))

    #expect(handled)
    #expect(broadcasts.isEmpty)
  }

  @Test("should settle a frame that is not JSON, which no retry can read")
  func unreadableIsSettled() async throws {
    let handled = try await handler.handleMessage("{not json")

    #expect(!handled)
    #expect(sink.messages(at: .error).isEmpty)
  }

  @Test("should rethrow cancellation while broadcasting the roster")
  func cancelledBroadcast() async throws {
    givenAccept()
    groupRepository.stub { stubs in
      stubs.broadcastMemberList = { _ in
        _ = try? await awaitCancellation()
        return .error(.networkError(message: "inbound pipeline stopped"))
      }
    }
    let handler = handler
    let message = groupInviteAcceptMessage(accepterName: "Bobo")
    let handling = Task { try await handler.handleMessage(message) }
    #expect(await waitUntil { broadcasts.count == 1 })

    handling.cancel()

    // The ordered pipeline awaiting this call sees the cancellation, and nothing logs it as an
    // error.
    await #expect(throws: CancellationError.self) { _ = try await handling.value }
    #expect(sink.messages(at: .error).isEmpty)
  }

  @Test("should fall back to the name we invited them by when accept carries no name")
  func acceptFallsBackToInvitedName() async throws {
    givenAccept()

    _ = try await handler.handleMessage(groupInviteAcceptMessage(accepterName: ""))

    #expect(
      acceptsMarked == [
        marked(accepterName: "Bob from contacts", accepterPairwiseDid: Self.accepterPairwiseDid)
      ])
  }

  @Test("should pass no accepter pairwise DID when the accept names none or a blank one")
  func acceptWithoutInvitee() async throws {
    // An accepter on an older client, whose accept carries no invitee, and one that sends it
    // blank.
    givenAccept()

    _ = try await handler.handleMessage(
      groupInviteAcceptMessage(accepterName: "Bobo", invitee: nil))
    _ = try await handler.handleMessage(
      groupInviteAcceptMessage(accepterName: "Bobo", invitee: " "))

    // The repository is told the accept names nobody, so it links nobody.
    #expect(
      acceptsMarked
        == Array(
          repeating: marked(accepterName: "Bobo", accepterPairwiseDid: nil), count: 2))
  }

  @Test("should reject accept when no pending invite matches the nonce")
  func acceptWithoutPendingInvite() async throws {
    // An accept nobody asked for.
    groupRepository.stub { stubs in stubs.validateInviteAccept = { _, _ in nil } }

    _ = try await handler.handleMessage(groupInviteAcceptMessage(accepterName: "Mallory"))

    #expect(acceptsMarked.isEmpty)
    #expect(broadcasts.isEmpty)
  }

  // MARK: - group-members

  @Test("should update members for the group named in the body")
  func updatesMembers() async throws {
    givenMembersUpdated()
    let message = groupMembersMessage(
      groupId: Self.groupId,
      members: [("Alice", Self.inviterGroupDid), ("Bobo", Self.accepterGroupDid)])

    let handled = try await handler.handleMessage(message)

    #expect(handled)
    #expect(
      memberUpdates == [
        .updateGroupMembers(
          groupId: Self.groupId, senderGroupDid: Self.inviterGroupDid,
          members: [
            GroupMember(name: "Alice", groupDid: Self.inviterGroupDid),
            GroupMember(name: "Bobo", groupDid: Self.accepterGroupDid),
          ])
      ])
  }

  @Test("should cut every name a group frame carries to a display name's length")
  func boundsNames() async throws {
    givenInvitesStored()
    givenAccept()
    givenMembersUpdated()
    let long = String(repeating: "😀", count: 100)
    let cut = String(repeating: "😀", count: DisplayNameSanitizer.maxCodePoints)

    _ = try await handler.handleMessage(groupInviteMessage(groupName: long, inviterName: long))
    _ = try await handler.handleMessage(groupInviteAcceptMessage(accepterName: long))
    _ = try await handler.handleMessage(
      groupMembersMessage(groupId: Self.groupId, members: [(long, Self.accepterGroupDid)]))

    #expect(storedInvites.map(\.groupName) == [cut])
    #expect(storedInvites.map(\.inviterName) == [cut])
    #expect(
      acceptsMarked == [marked(accepterName: cut, accepterPairwiseDid: Self.accepterPairwiseDid)])
    #expect(
      memberUpdates == [
        .updateGroupMembers(
          groupId: Self.groupId, senderGroupDid: Self.inviterGroupDid,
          members: [GroupMember(name: cut, groupDid: Self.accepterGroupDid)])
      ])
  }

  @Test("should keep a member whose name is blank and drop one with no DID")
  func keepsNamelessDropsDidless() async throws {
    // A list where one entry has no name and one has no DID.
    givenMembersUpdated()
    let message = groupMembersMessage(
      groupId: Self.groupId, members: [("", Self.accepterGroupDid), ("Nameless", "")])

    _ = try await handler.handleMessage(message)

    // A nameless member is still routable; a DID-less one is not.
    #expect(
      memberUpdates == [
        .updateGroupMembers(
          groupId: Self.groupId, senderGroupDid: Self.inviterGroupDid,
          members: [GroupMember(name: "", groupDid: Self.accepterGroupDid)])
      ])
  }

  @Test("should pass on the roster entry marked as the creator, and only a literal true")
  func passesCreatorEntry() async throws {
    // A roster marking one entry true and another with a string.
    givenMembersUpdated()
    let message = groupMembersMessage(
      groupId: Self.groupId,
      members: [
        ("Alice", Self.inviterGroupDid), ("Bobo", Self.accepterGroupDid),
        ("Caty", Self.creatorGroupDid),
      ],
      admin: [Self.creatorGroupDid: .bool(true), Self.accepterGroupDid: .string("true")])

    _ = try await handler.handleMessage(message)

    let members = memberUpdates.compactMap {
      if case .updateGroupMembers(_, _, let members) = $0 { members } else { nil }
    }
    #expect(members.first?.map(\.isAdmin) == [false, false, true])
  }

  @Test("should ignore group-members without a group id")
  func membersWithoutGroupId() async throws {
    // A member list with no group_id: unroutable.
    var member = JSONObject()
    member.put("name", "Alice")
    member.put("did", Self.inviterGroupDid)
    var body = JSONObject()
    body.put("members", JSONArray([.object(member)]))
    var message = JSONObject()
    message.put("type", Self.typeGroupMembers)
    message.put("from", Self.inviterGroupDid)
    message.put("body", body)

    _ = try await handler.handleMessage(message.serialized() ?? "")

    #expect(memberUpdates.isEmpty)
  }

  @Test("should pass the sender DID through so the repository can authorise the roster")
  func passesSender() async throws {
    givenMembersUpdated()

    // A roster arrives from Bob's group DID.
    _ = try await handler.handleMessage(
      groupMembersMessage(
        groupId: Self.groupId, members: [("Bobo", Self.accepterGroupDid)],
        from: Self.accepterGroupDid))

    // The sender travels with the list: routing is not authorisation.
    let senders = memberUpdates.compactMap {
      if case .updateGroupMembers(let groupId, let sender, _) = $0 {
        "\(groupId) \(sender)"
      } else {
        nil
      }
    }
    #expect(senders == ["\(Self.groupId) \(Self.accepterGroupDid)"])
  }

  @Test("should ignore group-members with no sender")
  func membersWithoutSender() async throws {
    // A roster with no `from`: nothing could be authorised against.
    let message = groupMembersMessage(
      groupId: Self.groupId, members: [("Alice", Self.inviterGroupDid)], from: "")

    _ = try await handler.handleMessage(message)

    #expect(memberUpdates.isEmpty)
  }

  @Test("should ignore an empty member list")
  func emptyMemberList() async throws {
    _ = try await handler.handleMessage(groupMembersMessage(groupId: Self.groupId, members: []))

    #expect(memberUpdates.isEmpty)
  }
}
