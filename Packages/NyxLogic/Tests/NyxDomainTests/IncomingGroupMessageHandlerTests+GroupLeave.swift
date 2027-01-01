import NyxFoundation
import NyxLogicTestSupport
import NyxProtocol
import Testing
import os

@testable import NyxDomain

/// The tests of `IncomingGroupMessageHandlerTests` on group-leave; group-remove; routing; cancellation; helpers.
extension IncomingGroupMessageHandlerTests {
  // MARK: - group-leave

  @Test("should record the leave of an authenticated sender for the group named in the body")
  func recordsLeave() async throws {
    groupRepository.stub { stubs in stubs.recordMemberLeft = { _, _ in .success(.left) } }

    let handled = try await handler.handleMessage(groupLeaveMessage())

    // The sender is the member who leaves, and nobody else.
    #expect(handled)
    #expect(
      leavesRecorded == [
        .recordMemberLeft(
          groupId: Self.groupId, memberGroupDid: Self.leaverGroupDid, successorDid: nil,
          fromLinkedDevice: false)
      ])
  }

  @Test("should take the name of the next admin only from the leaver's own phone, over the ratchet")
  func successorOfALeave() async throws {
    groupRepository.stub { stubs in stubs.recordMemberLeft = { _, _ in .success(.left) } }
    let next = Self.inviterGroupDid
    let tooLong = "did:key:z" + String(repeating: "a", count: PeerDID.maxCharacters)
    let cases: [(admin: JSONValue?, channel: String, via: Bool, successor: String?)] = [
      (.string(next), InboundChannel.ratchet, false, next),
      (.string(next), InboundChannel.ratchet, true, nil),
      (.string(next), InboundChannel.bare, false, nil),
      (.string(tooLong), InboundChannel.ratchet, false, nil),
      (.string("  "), InboundChannel.ratchet, false, nil),
      (.bool(true), InboundChannel.ratchet, false, nil),
      (nil, InboundChannel.ratchet, false, nil),
    ]

    for (admin, channel, via, _) in cases {
      _ = try await handler.handleMessage(
        groupLeaveMessage(admin: admin, channel: channel, via: via))
    }

    #expect(
      leavesRecorded
        == cases.map {
          .recordMemberLeft(
            groupId: Self.groupId, memberGroupDid: Self.leaverGroupDid,
            successorDid: $0.successor, fromLinkedDevice: $0.via)
        })
  }

  @Test(
    "a group frame replays the frames parked for want of a payment token, a chat frame does not")
  func groupFrameReplaysParked() async throws {
    let replays = OSAllocatedUnfairLock(initialState: 0)
    let handler = IncomingGroupMessageHandler(
      groupRepository: groupRepository, pendingFrames: pendingFrames,
      messageDeletion: messageDeletion, retryParked: { replays.withLock { $0 += 1 } },
      clock: ManualClock(wallMillis: 1_760_000_000_000), log: NyxLog(.groups))
    groupRepository.stub { stubs in stubs.recordMemberLeft = { _, _ in .success(.left) } }

    _ = try await handler.handleMessage(
      #"{"id":"m","type":"https://didcomm.org/navia/1.0/chat","body":{}}"#)
    _ = try await handler.handleMessage(groupLeaveMessage())
    while replays.withLock({ $0 }) == 0 { await Task.yield() }

    #expect(replays.withLock { $0 } == 1)
  }

  private var erasesRecorded: [FakeMessageDeletionRepository.Call] {
    messageDeletion.calls.filter {
      if case .applyDeleteAllFrom = $0 { true } else { false }
    }
  }

  @Test("should erase only the leaver's messages of that group when the leave asks for it")
  func leaveWithEraseErasesTheLeaversRows() async throws {
    groupRepository.stub { stubs in
      stubs.findGroupIdByMemberDid = { _ in Self.groupId }
      stubs.recordMemberLeft = { _, _ in .success(.left) }
    }

    _ = try await handler.handleMessage(groupLeaveMessage(erase: .bool(true)))

    #expect(
      erasesRecorded == [
        .applyDeleteAllFrom(conversationId: Self.groupId, authorDid: Self.leaverGroupDid)
      ])
    #expect(leavesRecorded.count == 1)
  }

  @Test("should erase nothing when the leave carries no erase flag, or one that is no true")
  func leaveWithoutEraseKeepsTheRows() async throws {
    groupRepository.stub { stubs in
      stubs.findGroupIdByMemberDid = { _ in Self.groupId }
      stubs.recordMemberLeft = { _, _ in .success(.left) }
    }

    for erase in [nil, .bool(false), .string("true"), .integer(1)] as [JSONValue?] {
      _ = try await handler.handleMessage(groupLeaveMessage(erase: erase))
    }

    #expect(erasesRecorded.isEmpty)
    #expect(leavesRecorded.count == 4)
  }

  @Test("should erase nothing for a sender that is no member of the group the frame names")
  func leaveFromANonMemberErasesNothing() async throws {
    groupRepository.stub { stubs in
      stubs.findGroupIdByMemberDid = { _ in "another-group" }
      stubs.recordMemberLeft = { _, _ in .success(.unknownMember) }
    }
    _ = try await handler.handleMessage(groupLeaveMessage(erase: .bool(true)))
    groupRepository.stub { stubs in stubs.findGroupIdByMemberDid = { _ in nil } }
    _ = try await handler.handleMessage(groupLeaveMessage(erase: .bool(true)))

    #expect(erasesRecorded.isEmpty)
  }

  @Test("should end in the same state when the frame is delivered again after a partial apply")
  func redeliveredLeaveWithErase() async throws {
    groupRepository.stub { stubs in
      stubs.findGroupIdByMemberDid = { _ in Self.groupId }
      stubs.recordMemberLeft = { _, _ in .success(.left) }
    }
    messageDeletion.stub { stubs in
      stubs.applyDeleteAllFrom = { _, _ in RemoteDeleteResult(erased: 2, tombstoned: 0) }
    }
    _ = try await handler.handleMessage(groupLeaveMessage(erase: .bool(true)))
    messageDeletion.stub { stubs in
      stubs.applyDeleteAllFrom = { _, _ in RemoteDeleteResult(erased: 0, tombstoned: 0) }
    }

    let handled = try await handler.handleMessage(groupLeaveMessage(erase: .bool(true)))

    #expect(handled)
    #expect(leavesRecorded.count == 2)
    #expect(erasesRecorded.count == 2)
  }

  @Test("should record a group-refused from its sender, and none without a group id or a sender")
  func recordsRefused() async throws {
    groupRepository.stub { stubs in stubs.recordInviteRefused = { _, _ in .success(true) } }

    let handled = try await handler.handleMessage(groupRefusedMessage())
    let noGroup = try await handler.handleMessage(groupRefusedMessage(groupId: ""))
    let noSender = try await handler.handleMessage(groupRefusedMessage(from: ""))

    #expect(handled)
    #expect(noGroup)
    #expect(noSender)
    let expected = FakeGroupRepository.Call.recordInviteRefused(
      groupId: Self.groupId, senderGroupDid: Self.leaverGroupDid)
    #expect(groupRepository.calls == [expected])
  }

  @Test("should rethrow a group-refused the repository failed to record, logging only its type")
  func refusedRecordFails() async throws {
    groupRepository.stub { stubs in
      stubs.recordInviteRefused = { _, _ in
        .error(.databaseError(message: "\(Self.leaverGroupDid) in \(Self.groupId)"))
      }
    }

    await #expect(throws: AppError.self) {
      _ = try await handler.handleMessage(groupRefusedMessage())
    }

    #expect(
      sink.messages(at: .error) == [
        "Failed to record group-refused: DatabaseError",
        "Exception handling group message: DatabaseError",
      ])
  }

  @Test("should ignore group-leave without a group id or a sender")
  func leaveWithoutGroupOrSender() async throws {
    let noGroup = try await handler.handleMessage(groupLeaveMessage(groupId: ""))
    let noSender = try await handler.handleMessage(groupLeaveMessage(from: ""))

    #expect(noGroup)
    #expect(noSender)
    #expect(leavesRecorded.isEmpty)
  }

  @Test("should claim every group-leave the repository drops and log it as fixed text")
  func leaveOutcomes() async throws {
    for outcome in GroupLeaveOutcome.allCases {
      let sink = RecordingLogSink()
      groupRepository.stub { stubs in stubs.recordMemberLeft = { _, _ in .success(outcome) } }

      let handled = try await handler(logging: sink).handleMessage(groupLeaveMessage())

      // The frame is claimed, so the pipeline ACKs it, and no identifier is logged.
      #expect(handled, "\(outcome) was not claimed")
      let logs = sink.entries.map(\.message)
      #expect(
        logs.allSatisfy { !$0.contains("did:") && !$0.contains(Self.groupId) },
        "Expected no identifier in \(logs)")

      // And a refused leave is a warning in every build.
      let refused = ![.left, .alreadyLeft].contains(outcome)
      #expect(sink.messages(at: .warning).count == (refused ? 1 : 0), "Warnings for \(outcome)")
    }
  }

  @Test("should rethrow a group-leave the repository failed to record and log only the error type")
  func leaveRecordFails() async throws {
    groupRepository.stub { stubs in
      stubs.recordMemberLeft = { _, _ in
        .error(.databaseError(message: "\(Self.leaverGroupDid) in \(Self.groupId)"))
      }
    }

    await #expect(throws: AppError.self) {
      _ = try await handler.handleMessage(groupLeaveMessage())
    }

    // The repository's failure, then the rethrow that hands it to the journal
    #expect(
      sink.messages(at: .error) == [
        "Failed to record group-leave: DatabaseError",
        "Exception handling group message: DatabaseError",
      ])
  }

  @Test("should rethrow cancellation while recording a group-leave")
  func cancelledLeave() async throws {
    groupRepository.stub { stubs in
      stubs.recordMemberLeft = { _, _ in
        _ = try? await awaitCancellation()
        return .error(.databaseError(message: "inbound pipeline stopped"))
      }
    }
    let handler = handler
    let message = groupLeaveMessage()
    let handling = Task { try await handler.handleMessage(message) }
    #expect(await waitUntil { leavesRecorded.count == 1 })

    handling.cancel()

    await #expect(throws: CancellationError.self) { _ = try await handling.value }
    #expect(sink.messages(at: .error).isEmpty)
  }

  // MARK: - group-remove

  @Test(
    "should record the removal of an authenticated sender for the group and member named in the body"
  )
  func recordsRemoval() async throws {
    groupRepository.stub { stubs in stubs.recordMemberRemoved = { _, _, _ in .success(.removed) } }

    let handled = try await handler.handleMessage(groupRemoveMessage())

    // The sender is who the repository checks against the creator; the body names the member.
    #expect(handled)
    #expect(
      removalsRecorded == [
        .recordMemberRemoved(
          groupId: Self.groupId, senderGroupDid: Self.creatorGroupDid,
          removedGroupDid: Self.leaverGroupDid)
      ])
  }

  @Test("hands over the mediator's time of a removal, and nothing where the frame has none")
  func removalDeliveredAt() async throws {
    groupRepository.stub { stubs in stubs.recordMemberRemoved = { _, _, _ in .success(.removed) } }
    var timed = try JSONObject(parsing: groupRemoveMessage())
    let mediatorTime: Int64 = 1_700_000_000_000
    timed.put(InboundReceivedAt.fieldReceivedAt, mediatorTime)

    _ = try await handler.handleMessage(try #require(timed.serialized()))
    _ = try await handler.handleMessage(groupRemoveMessage())

    #expect(groupRepository.removalsDeliveredAt == [1_700_000_000_000, nil])
  }

  @Test("should ignore group-remove without a group id, a member or a sender")
  func removeWithoutFields() async throws {
    let noGroup = try await handler.handleMessage(groupRemoveMessage(groupId: ""))
    let noMember = try await handler.handleMessage(groupRemoveMessage(did: ""))
    let noSender = try await handler.handleMessage(groupRemoveMessage(from: ""))

    #expect(noGroup)
    #expect(noMember)
    #expect(noSender)
    #expect(removalsRecorded.isEmpty)
  }

  @Test("should claim every group-remove the repository drops and log it as fixed text")
  func removeOutcomes() async throws {
    for outcome in GroupRemoveOutcome.allCases {
      let sink = RecordingLogSink()
      groupRepository.stub { stubs in
        stubs.recordMemberRemoved = { _, _, _ in .success(outcome) }
      }

      let handled = try await handler(logging: sink).handleMessage(groupRemoveMessage())

      // The frame is claimed and no identifier is logged.
      #expect(handled, "\(outcome) was not claimed")
      let logs = sink.entries.map(\.message)
      #expect(
        logs.allSatisfy { !$0.contains("did:") && !$0.contains(Self.groupId) },
        "Expected no identifier in \(logs)")

      // And a refused removal is a warning in every build; one kept until the creator is known is
      // not refused.
      let applied: Set<GroupRemoveOutcome> = [
        .removed, .removedUnknown, .removedUs, .alreadyGone, .pendingCreator,
      ]
      #expect(
        sink.messages(at: .warning).count == (applied.contains(outcome) ? 0 : 1),
        "Warnings for \(outcome)")
    }
  }

  @Test("should rethrow a group-remove the repository failed to record and log only the error type")
  func removeRecordFails() async throws {
    groupRepository.stub { stubs in
      stubs.recordMemberRemoved = { _, _, _ in
        .error(.databaseError(message: "\(Self.leaverGroupDid) in \(Self.groupId)"))
      }
    }

    await #expect(throws: AppError.self) {
      _ = try await handler.handleMessage(groupRemoveMessage())
    }

    // The repository's failure, then the rethrow that hands it to the journal
    #expect(
      sink.messages(at: .error) == [
        "Failed to record group-remove: DatabaseError",
        "Exception handling group message: DatabaseError",
      ])
  }

  // MARK: - Routing

  @Test("should report group-remove as a group message")
  func removeIsGroupMessage() {
    #expect(handler.isGroupMessage(Self.typeGroupRemove))
  }

  @Test("should report group-leave as a group message")
  func leaveIsGroupMessage() {
    #expect(handler.isGroupMessage(Self.typeGroupLeave))
  }

  @Test("should not claim messages that are not group messages")
  func notAGroupMessage() async throws {
    // A plain chat message.
    var message = JSONObject()
    message.put("type", "https://example.org/protocols/basic/1.0/message")
    message.put("from", Self.inviterPairwiseDid)
    message.put("body", "hello")

    let handled = try await handler.handleMessage(message.serialized() ?? "")

    #expect(!handled)
  }

  // MARK: - Cancellation

  @Test("should rethrow cancellation while storing a group invite")
  func cancelledInviteStore() async throws {
    groupRepository.stub { stubs in
      stubs.storeIncomingInvite = { _ in
        _ = try? await awaitCancellation()
        return .error(.databaseError(message: "inbound pipeline stopped"))
      }
    }
    let handler = handler
    let message = groupInviteMessage(groupName: "Projekat", inviterName: "Alice")
    let handling = Task { try await handler.handleMessage(message) }
    #expect(await waitUntil { storedInvites.count == 1 })

    handling.cancel()

    // The ordered pipeline awaiting this call sees the cancellation.
    await #expect(throws: CancellationError.self) { _ = try await handling.value }
    #expect(sink.messages(at: .error).isEmpty)
  }

  @Test("should rethrow cancellation while validating an invite accept")
  func cancelledValidation() async throws {
    groupRepository.stub { stubs in
      stubs.validateInviteAccept = { _, _ in throw CancellationError() }
    }

    await #expect(throws: CancellationError.self) {
      _ = try await handler.handleMessage(groupInviteAcceptMessage(accepterName: "Bobo"))
    }
  }

  @Test("should rethrow cancellation while updating members")
  func cancelledMemberUpdate() async throws {
    groupRepository.stub { stubs in
      stubs.updateGroupMembers = { _, _, _ in
        _ = try? await awaitCancellation()
        return .error(.databaseError(message: "inbound pipeline stopped"))
      }
    }
    let handler = handler
    let message = groupMembersMessage(
      groupId: Self.groupId, members: [("Alice", Self.inviterGroupDid)])
    let handling = Task { try await handler.handleMessage(message) }
    #expect(await waitUntil { memberUpdates.count == 1 })

    handling.cancel()

    await #expect(throws: CancellationError.self) { _ = try await handling.value }
  }

  @Test("should rethrow an ordinary failure, so the journal keeps the frame for a retry")
  func ordinaryFailure() async throws {
    // A read on the way fails; the writes answer a result on iOS rather than throwing.
    groupRepository.stub { stubs in
      stubs.validateInviteAccept = { _, _ in throw TestFailure("disk full") }
    }

    await #expect(throws: TestFailure.self) {
      _ = try await handler.handleMessage(groupInviteAcceptMessage(accepterName: "Bobo"))
    }

    #expect(sink.messages(at: .error) == ["Exception handling group message: TestFailure"])
  }

  // MARK: - Helpers

  func pendingInvite() -> GroupInvite {
    GroupInvite(
      id: "invite-1", groupId: Self.groupId, inviteeContactId: Self.inviterPairwiseDid,
      inviterGroupDid: Self.inviterGroupDid, nonce: Self.nonce, contactName: "Bob from contacts",
      createdAt: 1_000, status: .pending)
  }

  /// An invite frame.
  func groupInviteMessage(
    groupName: String, inviterName: String, adminDid: String? = nil, withBundle: Bool = true,
    timer: JSONValue? = nil
  ) -> String {
    var body = JSONObject()
    body.put("group_id", Self.groupId)
    body.put("did", Self.inviterGroupDid)
    body.put("nonce", Self.nonce)
    body.put("group_name", groupName)
    body.put("inviter_name", inviterName)
    body.put("invitee", Self.ourPairwiseDid)
    if let adminDid { body.put("admin_did", adminDid) }
    if withBundle { body.put("rk", FakeNaviaRepository.testBundle.encoded()) }
    if let timer { body["timer"] = timer }
    var message = JSONObject()
    message.put("id", "msg-1")
    message.put("type", Self.typeGroupInvite)
    message.put("from", Self.inviterPairwiseDid)
    message.put("to", JSONArray([Self.ourPairwiseDid]))
    message.put("body", body)
    return message.serialized() ?? ""
  }

  /// An accept frame; `invitee` nil leaves the accepter's pairwise DID out, as an older client
  /// does.
  func groupInviteAcceptMessage(
    accepterName: String,
    invitee: String? = Self.accepterPairwiseDid
  ) -> String {
    var body = JSONObject()
    body.put("group_id", Self.groupId)
    body.put("nonce", Self.nonce)
    body.put("name", accepterName)
    if let invitee { body.put("invitee", invitee) }
    var message = JSONObject()
    message.put("id", "msg-2")
    message.put("type", Self.typeGroupInviteAccept)
    message.put("from", Self.accepterGroupDid)
    message.put("body", body)
    return message.serialized() ?? ""
  }

  /// A leave frame.
  func groupLeaveMessage(
    groupId: String = Self.groupId, from: String = Self.leaverGroupDid, erase: JSONValue? = nil,
    admin: JSONValue? = nil, channel: String? = nil, via: Bool = false
  ) -> String {
    var body = JSONObject()
    body.put("group_id", groupId)
    if let erase { try? body.put("erase", erase) }
    if let admin { try? body.put("admin", admin) }
    var message = JSONObject()
    message.put("id", "msg-4")
    message.put("type", Self.typeGroupLeave)
    message.put("from", from)
    message.put("to", JSONArray([Self.inviterGroupDid]))
    message.put("body", body)
    if let channel { message.put(InboundChannel.fieldChannel, channel) }
    if via { message.put(InboundMessageJson.fieldVia, "did:key:zLeaverLaptop") }
    return message.serialized() ?? ""
  }

  /// The frame of an inviter who did not take us in.
  func groupRefusedMessage(
    groupId: String = Self.groupId, from: String = Self.leaverGroupDid
  ) -> String {
    var body = JSONObject()
    body.put("group_id", groupId)
    var message = JSONObject()
    message.put("id", "msg-6")
    message.put("type", DIDCommType.groupRefused.rawValue)
    message.put("from", from)
    message.put("to", JSONArray([Self.inviterGroupDid]))
    message.put("body", body)
    return message.serialized() ?? ""
  }

  /// A removal frame.
  func groupRemoveMessage(
    groupId: String = Self.groupId, did: String = Self.leaverGroupDid,
    from: String = Self.creatorGroupDid
  ) -> String {
    var body = JSONObject()
    body.put("group_id", groupId)
    body.put("did", did)
    var message = JSONObject()
    message.put("id", "msg-5")
    message.put("type", Self.typeGroupRemove)
    message.put("from", from)
    message.put("to", JSONArray([Self.inviterGroupDid]))
    message.put("body", body)
    return message.serialized() ?? ""
  }

  /// A roster frame; `admin` gives the `admin` value of the entries it names.
  func groupMembersMessage(
    groupId: String,
    members: [(name: String, did: String)],
    from: String = Self.inviterGroupDid,
    admin: [String: JSONValue] = [:]
  ) -> String {
    var entries = JSONArray()
    for (name, did) in members {
      var entry = JSONObject()
      entry.put("name", name)
      entry.put("did", did)
      if let flag = admin[did] { entry["admin"] = flag }
      entries.put(.object(entry))
    }
    var body = JSONObject()
    body.put("group_id", groupId)
    body.put("members", entries)
    var message = JSONObject()
    message.put("id", "msg-3")
    message.put("type", Self.typeGroupMembers)
    message.put("from", from)
    message.put("body", body)
    return message.serialized() ?? ""
  }
}
