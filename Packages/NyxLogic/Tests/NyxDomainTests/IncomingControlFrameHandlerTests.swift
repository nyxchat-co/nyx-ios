import Foundation
import NyxFixtures
import NyxFoundation
import NyxLogicTestSupport
import NyxProtocol
import Testing

@testable import NyxDomain

/// `IncomingControlFrameHandler` against nyx-android's five control frame handlers
/// (`IncomingChatTimerHandler`, `IncomingReactionHandler`, `IncomingMessageEditHandler`,
/// `IncomingMessageDeleteHandler`, `IncomingContactConfirmHandler`): the frame is read, its proven
/// sender resolved to a direct or group chat, and what cannot be used is settled, not retried. The
/// frames are the fixture's, so a frame the fixture says a receiver reads is read here and one it
/// says is dropped is dropped.
@Suite(.timeLimit(.minutes(1)))
struct IncomingControlFrameHandlerTests {
  private static let peerDid = "did:peer:2.EzPeerPairwiseDid"
  private static let ourDid = "did:peer:2.EzOurPairwiseDid"
  private static let memberDid = "did:peer:2.EzMemberGroupDid"
  private static let ourGroupDid = "did:peer:2.EzOurGroupDid"
  private static let threadDid = "did:peer:2.EzOrganisationThreadDid"

  private let messages = FakeMessageRepository()
  private let groups = FakeGroupRepository()
  private let control = FakeMessageControlRepository()
  private let verification = FakeContactVerificationRepository()
  private let deletion = FakeMessageDeletionRepository()
  private let clock = ManualClock(wallMillis: 1_000_000)
  private let conversationsByDid = StubTable<Conversation?>()
  private let logSink = RecordingLogSink()
  private let handler: IncomingControlFrameHandler

  init() {
    let conversationsByDid = conversationsByDid
    messages.stub { stubs in
      stubs.findConversationByParticipantDid = { conversationsByDid.answer($0) ?? nil }
    }
    handler = IncomingControlFrameHandler(
      sender: ControlFrameSender(messageRepository: messages, groupRepository: groups),
      repository: control, verification: verification, deletion: deletion,
      chatDelete: IncomingChatDeleteHandler(
        sender: ControlFrameSender(messageRepository: messages, groupRepository: groups),
        messages: messages, deletion: deletion, log: logSink.log(.chat)),
      clock: clock, log: logSink.log(.chat))
  }

  @Test("should read every frame the fixture says a receiver reads, from a contact")
  func readsTheValidFrames() async throws {
    givenDirect()
    var read = 0

    for frame in try ControlFramesFixture.frames() where frame.isValid {
      let lines = try await handle(envelope(frame.type, body: .object(frame.body)))

      #expect(lines.count == 1, "\(frame.name)")
      #expect(lines.first?.hasSuffix(outcomeSuffix(of: frame.type)) == true, "\(frame.name)")
      read += 1
    }

    #expect(read == 26)
  }

  @Test(
    "should hand a contact-confirm to the verification with the chat, the peer, our DID and the proof, and only from a direct chat"
  )
  func appliesAConfirm() async throws {
    givenDirect()
    verification.stub { stubs in stubs.applyContactConfirm = { _, _, _, _ in true } }
    let proof = (0..<32).map { UInt8($0) }
    let body = JSONValue.object(JSONObject(["proof": .string(Base64Url.encode(proof))]))

    let lines = try await handle(envelope(DIDCommType.contactConfirm.rawValue, body: body))

    #expect(lines == ["A contact-confirm verified a contact"])
    #expect(
      verification.calls == [
        .applyContactConfirm(
          conversationId: "c1", peerDid: Self.peerDid, ourDid: Self.ourDid, proof: proof)
      ])

    // a group member, an unknown sender and a proof that is not 32 bytes never reach it
    conversationsByDid.set(Self.peerDid, nil)
    _ = try await handle(envelope(DIDCommType.contactConfirm.rawValue, body: body))
    givenDirect()
    _ = try await handle(
      envelope(DIDCommType.contactConfirm.rawValue, body: ["proof": "short"]))
    #expect(verification.calls.count == 1)
  }

  @Test("should drop every frame the fixture says a receiver does not read, before any lookup")
  func dropsTheInvalidFrames() async throws {
    givenDirect()
    var dropped = 0

    for frame in try ControlFramesFixture.frames() where !frame.isValid {
      let lines = try await handle(envelope(frame.type, body: .object(frame.body)))

      #expect(lines.count == 1, "\(frame.name)")
      #expect(lines.first?.hasPrefix("Unreadable ") == true, "\(frame.name)")
      #expect(lines.first?.hasSuffix(" dropped") == true, "\(frame.name)")
      dropped += 1
    }
    #expect(messages.calls.isEmpty)

    #expect(dropped == 35)
  }

  @Test("should name each type in its own log line")
  func namesTheFrame() async throws {
    givenDirect()

    for type in controlTypes {
      let lines = try await handle(envelope(type.rawValue, body: ["nothing": "here"]))

      let name = String(type.rawValue.split(separator: "/").last ?? "")
      #expect(lines == ["Unreadable \(name) dropped"])
    }
  }

  @Test("should ignore any other type, without a lookup or a line")
  func otherType() async throws {
    givenDirect()

    for type in [
      "https://didcomm.org/navia/1.0/delivered", "", "https://didcomm.org/navia/1.0/Reaction",
    ] {
      try await handler.handleMessage(envelope(type, body: ["ids": ["m1"]]))
    }

    #expect(messages.calls.isEmpty)
    #expect(groups.calls.isEmpty)
    #expect(logSink.entries.isEmpty)
  }

  @Test("should ignore a frame with no sender DID")
  func blankSender() async throws {
    for from in ["", "  "] {
      try await handler.handleMessage(
        envelope(DIDCommType.reaction.rawValue, from: from, body: reaction()))
    }

    #expect(messages.calls.isEmpty)
    #expect(logSink.messages == Array(repeating: "A reaction with no sender DID ignored", count: 2))
  }

  @Test("should settle a message that is not JSON, and one whose body is not an object")
  func unreadableMessage() async throws {
    // a message that is not JSON is none of the five types: settled, and the journal ACKs it
    #expect(try await handle("not json") == ["Unreadable control frame ignored"])
    #expect(try await handle("") == ["Unreadable control frame ignored"])

    for body: JSONValue? in [nil, "text", .integer(5), .null, .array([])] {
      let lines = try await handle(envelope(DIDCommType.chatTimer.rawValue, body: body))
      #expect(lines == ["Unreadable chat-timer dropped"])
    }
    #expect(messages.calls.isEmpty)
  }

  @Test("should ignore a frame whose sender no direct or group chat has, a whistle thread included")
  func unknownSenders() async throws {
    conversationsByDid.set(
      Self.threadDid, conversation("w1", .whistle, Self.ourDid, Self.threadDid))
    conversationsByDid.set(Self.peerDid, nil)

    for from in [Self.threadDid, Self.peerDid, Self.ourDid] {
      for type in controlTypes {
        let lines = try await handle(envelope(type.rawValue, from: from, body: validBody(type)))
        #expect(lines.count == 1, "\(from) \(type)")
        #expect(lines.first?.hasSuffix(Self.notReachable) == true, "\(from) \(type)")
      }
    }
  }

  @Test("should ignore a frame that claims to come from our own DID")
  func ourOwnDid() async throws {
    // the conversation lookup finds our own DID as the participant of the chat
    conversationsByDid.set(Self.ourDid, conversation("c1", .direct, Self.ourDid, Self.peerDid))

    let lines = try await handle(
      envelope(DIDCommType.reaction.rawValue, from: Self.ourDid, body: reaction()))

    #expect(lines == ["A reaction" + Self.notReachable])
  }

  @Test("should read a frame from a group member, except a contact-confirm")
  func groupMember() async throws {
    conversationsByDid.set(Self.memberDid, nil)
    groups.stub { stubs in
      stubs.findGroupIdByMemberDid = { $0 == Self.memberDid ? "g1" : nil }
      stubs.getOurGroupDid = { _ in Self.ourGroupDid }
    }
    messages.stub { stubs in
      stubs.findConversationByParticipantDid = { _ in nil }
      stubs.getConversationById = { id in
        id == "g1" ? self.conversation("g1", .group, Self.ourGroupDid, Self.memberDid) : nil
      }
    }

    for type in controlTypes {
      let lines = try await handle(
        envelope(type.rawValue, from: Self.memberDid, body: validBody(type)))

      if type == .contactConfirm {
        #expect(lines == ["A contact-confirm" + Self.notReachable])
      } else {
        #expect(lines.count == 1)
        #expect(lines.first?.hasSuffix(outcomeSuffix(of: type.rawValue)) == true, "\(type)")
      }
    }
  }

  @Test("should rethrow a failed lookup by type name, so the journal runs the frame again")
  func failedLookup() async throws {
    struct Broken: Error, CustomStringConvertible {
      var description: String { "did:peer:2.EzSecretIdentifier" }
    }
    messages.stub { stubs in
      stubs.findConversationByParticipantDid = { _ in throw Broken() }
    }

    for type in controlTypes {
      let before = logSink.messages(at: .error).count
      await #expect(throws: Broken.self) {
        try await handler.handleMessage(
          envelope(type.rawValue, from: Self.peerDid, body: validBody(type)))
      }

      let lines = logSink.messages(at: .error).dropFirst(before)
      #expect(lines.count == 1)
      #expect(lines.first?.hasSuffix(": Broken") == true, "\(lines)")
    }
    #expect(logSink.entries.allSatisfy { !$0.message.contains("EzSecretIdentifier") })
  }

  @Test("should rethrow a cancellation, and log nothing for it")
  func cancellation() async throws {
    messages.stub { stubs in
      stubs.findConversationByParticipantDid = { _ in throw CancellationError() }
    }

    await #expect(throws: CancellationError.self) {
      try await handler.handleMessage(
        envelope(DIDCommType.reaction.rawValue, from: Self.peerDid, body: reaction()))
    }

    #expect(logSink.messages(at: .error).isEmpty)
  }

  @Test("should do nothing with a frame it reads but look its sender up")
  func changesNothing() async throws {
    givenDirect()

    for type in controlTypes {
      try await handler.handleMessage(
        envelope(type.rawValue, from: Self.peerDid, body: validBody(type)))
    }

    // no receipt, no message, no conversation change, no notification
    #expect(messages.calls.allSatisfy { $0 == .findConversationByParticipantDid(Self.peerDid) })
    #expect(messages.calls.count == controlTypes.count)
    #expect(groups.calls.isEmpty)
  }

  // MARK: The message delete

  @Test("should hand a message-delete to the deletion with the chat, the proven sender and the ids")
  func appliesADelete() async throws {
    givenDirect()
    deletion.stub { $0.applyDelete = { _, _, _ in RemoteDeleteResult(erased: 2, tombstoned: 1) } }

    let lines = try await handle(
      envelope(DIDCommType.messageDelete.rawValue, body: ["ids": ["m1", "m2", "m3"]]))

    #expect(lines == ["A message-delete erased 2, tombstoned 1"])
    #expect(
      deletion.calls == [
        .applyDelete(conversationId: "c1", authorDid: Self.peerDid, wireIds: ["m1", "m2", "m3"])
      ])
  }

  @Test("should not apply a message-delete from a stranger, or one whose body is unreadable")
  func ignoresADelete() async throws {
    givenDirect()
    for body: JSONValue in [["ids": []], ["ids": [""]], ["nothing": "here"]] {
      try await handler.handleMessage(envelope(DIDCommType.messageDelete.rawValue, body: body))
    }
    conversationsByDid.set(Self.peerDid, nil)
    try await handler.handleMessage(
      envelope(DIDCommType.messageDelete.rawValue, body: ["ids": ["m1"]]))

    #expect(deletion.calls.isEmpty)
  }

  @Test("should rethrow a failed delete by type name, so the journal runs the frame again")
  func failedDelete() async throws {
    struct Broken: Error, CustomStringConvertible {
      var description: String { "did:peer:2.EzSecretIdentifier" }
    }
    givenDirect()
    deletion.stub { $0.applyDelete = { _, _, _ in throw Broken() } }

    await #expect(throws: Broken.self) {
      try await handler.handleMessage(
        envelope(DIDCommType.messageDelete.rawValue, body: ["ids": ["m1"]]))
    }

    #expect(logSink.messages(at: .error) == ["Exception while handling a message-delete: Broken"])
  }

  // MARK: The chat timer

  @Test("should adopt a chat-timer in the chat of its sender, drawn at the time it was delivered")
  func adoptsTheTimer() async throws {
    givenDirect()
    clock.setWall(Date(timeIntervalSince1970: 1_700_000_100))
    var json = try JSONObject(
      parsing: envelope(DIDCommType.chatTimer.rawValue, body: ["secs": 300, "rev": 4]))
    json.put("received_at", Int64(1_700_000_000_000))

    try await handler.handleMessage(json.serialized() ?? "")

    // The delivery time is read as the mediator wrote it, and never later than now
    #expect(
      control.calls == [
        .applyChatTimer(
          conversationId: "c1", byDid: Self.peerDid, timer: ChatTimer(secs: 300, rev: 4),
          receivedAt: 1_700_000_000_000)
      ])
  }

  @Test("should draw the line at the local clock when the frame has no delivery time")
  func timerWithoutDeliveryTime() async throws {
    givenDirect()

    try await handler.handleMessage(
      envelope(DIDCommType.chatTimer.rawValue, body: ["secs": 0, "rev": 2]))

    #expect(
      control.calls == [
        .applyChatTimer(
          conversationId: "c1", byDid: Self.peerDid, timer: ChatTimer(secs: 0, rev: 2),
          receivedAt: 1_000_000)
      ])
  }

  @Test("should log that a replayed chat-timer changed nothing")
  func replayedTimer() async throws {
    givenDirect()
    control.stub { $0.applyChatTimer = { _, _, _, _ in false } }

    let lines = try await handle(
      envelope(DIDCommType.chatTimer.rawValue, body: ["secs": 60, "rev": 1]))

    #expect(lines == ["A chat-timer changed nothing"])
  }

  @Test("should not adopt a chat-timer from a sender that is not a party of a chat")
  func timerFromAStranger() async throws {
    conversationsByDid.set(Self.peerDid, nil)

    try await handler.handleMessage(
      envelope(DIDCommType.chatTimer.rawValue, body: ["secs": 60, "rev": 1]))

    #expect(control.calls.isEmpty)
  }

  @Test("should not adopt a chat-timer whose body is unreadable")
  func unreadableTimer() async throws {
    givenDirect()

    for body: JSONValue in [["secs": 10, "rev": 1], ["secs": 60, "rev": 0], ["secs": 60]] {
      try await handler.handleMessage(envelope(DIDCommType.chatTimer.rawValue, body: body))
    }

    #expect(control.calls.isEmpty)
  }

  @Test("should rethrow a failed adoption by type name, so the journal runs the frame again")
  func failedAdoption() async throws {
    struct Broken: Error {}
    givenDirect()
    control.stub { $0.applyChatTimer = { _, _, _, _ in throw Broken() } }

    await #expect(throws: Broken.self) {
      try await handler.handleMessage(
        envelope(DIDCommType.chatTimer.rawValue, body: ["secs": 60, "rev": 1]))
    }

    #expect(logSink.messages(at: .error).count == 1)
    #expect(logSink.messages(at: .error).first?.hasSuffix(": Broken") == true)
  }

  // MARK: Reactions and edits

  @Test(
    "should apply a reaction and an edit in the chat of their sender, with the body a parked op keeps"
  )
  func appliesReactionsAndEdits() async throws {
    givenDirect()
    let edit: JSONValue = ["id": "m1", "at": 2, "text": "edited"]

    try await handler.handleMessage(envelope(DIDCommType.reaction.rawValue, body: reaction()))
    try await handler.handleMessage(envelope(DIDCommType.messageEdit.rawValue, body: edit))

    let reactionBody = ReactionBody(targetId: "m1", targetSender: Self.peerDid, emoji: "👍", at: 5)
    let editBody = MessageEditBody(id: "m1", at: 2, text: "edited")
    let expected: [FakeMessageControlRepository.Call] = [
      .applyReaction(
        conversationId: "c1", reactorDid: Self.peerDid, body: reactionBody,
        payload: reaction().objectValue?.serialized() ?? ""),
      .applyEdit(
        conversationId: "c1", authorDid: Self.peerDid, body: editBody,
        payload: edit.objectValue?.serialized() ?? ""),
    ]
    #expect(control.calls == expected)
  }

  @Test(
    "should log what the repository did with a reaction or an edit",
    arguments: [ControlOutcome.applied, .parked, .ignored])
  func logsTheOutcome(outcome: ControlOutcome) async throws {
    givenDirect()
    control.stub { $0.applyFrame = { outcome } }

    let reactionLines = try await handle(
      envelope(DIDCommType.reaction.rawValue, body: reaction()))
    let editLines = try await handle(
      envelope(DIDCommType.messageEdit.rawValue, body: ["id": "m1", "at": 2, "text": "edited"]))

    #expect(reactionLines == ["A reaction \(outcome.rawValue)"])
    #expect(editLines == ["A message-edit \(outcome.rawValue)"])
  }

  @Test(
    "should rethrow a failed reaction or edit by type name, so the journal runs the frame again",
    arguments: [DIDCommType.reaction, .messageEdit])
  func failedApply(type: DIDCommType) async throws {
    struct Broken: Error {}
    givenDirect()
    control.stub { $0.applyFrame = { throw Broken() } }

    await #expect(throws: Broken.self) {
      try await handler.handleMessage(envelope(type.rawValue, body: validBody(type)))
    }

    #expect(logSink.messages(at: .error).first?.hasSuffix(": Broken") == true)
  }

  // MARK: The names

  @Test(
    "should hand a profile to the peer's chat, or to the group member, and a group-info to its group"
  )
  func appliesNames() async throws {
    givenDirect()
    var json = try JSONObject(
      parsing: envelope(DIDCommType.profile.rawValue, body: validBody(.profile)))
    json.put("received_at", Int64(1_700_000_000_000))
    clock.setWall(Date(timeIntervalSince1970: 1_700_000_100))

    try await handler.handleMessage(json.serialized() ?? "")

    #expect(
      control.calls == [
        .applyPeerName(
          conversationId: "c1", peerDid: Self.peerDid, name: ProfileName(rev: 7, value: "Ana"),
          receivedAt: 1_700_000_000_000)
      ])

    conversationsByDid.set(Self.memberDid, nil)
    groups.stub { stubs in
      stubs.findGroupIdByMemberDid = { _ in "g1" }
      stubs.getOurGroupDid = { _ in Self.ourGroupDid }
    }
    messages.stub { stubs in
      stubs.findConversationByParticipantDid = { _ in nil }
      stubs.getConversationById = { _ in
        self.conversation("g1", .group, Self.ourGroupDid, Self.memberDid)
      }
    }
    try await handler.handleMessage(
      envelope(DIDCommType.profile.rawValue, from: Self.memberDid, body: validBody(.profile)))
    try await handler.handleMessage(
      envelope(DIDCommType.groupInfo.rawValue, from: Self.memberDid, body: validBody(.groupInfo)))

    let calls = control.calls.dropFirst()
    #expect(
      calls.map(\.self).prefix(1) == [
        .applyMemberName(
          groupId: "g1", memberDid: Self.memberDid, name: ProfileName(rev: 7, value: "Ana"))
      ])
    guard case .applyGroupName(let groupId, let byDid, let name, _)? = calls.last else {
      Issue.record("no group name applied")
      return
    }
    #expect(groupId == "g1" && byDid == Self.memberDid)
    #expect(name == ProfileName(rev: 7, value: "Family"))
  }

  @Test(
    "should hand a picture to a direct chat only, and keep the name when the picture is unreadable")
  func appliesPictures() async throws {
    givenDirect()
    let jpeg = JavaBase64.encode([0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3])
    let good = ProfileAvatar(rev: 4, jpeg: [0xFF, 0xD8, 0xFF, 0xE0, 1, 2, 3])
    let cases: [(JSONValue, [FakeMessageControlRepository.Call])] = [
      (
        ["avatar": ["rev": 4, "jpeg": .string(jpeg)]],
        [.applyPeerAvatar(conversationId: "c1", peerDid: Self.peerDid, avatar: good)]
      ),
      (
        ["avatar": ["rev": 5]],
        [
          .applyPeerAvatar(
            conversationId: "c1", peerDid: Self.peerDid, avatar: ProfileAvatar(rev: 5, jpeg: nil))
        ]
      ),
    ]
    for (body, expected) in cases {
      try await handler.handleMessage(envelope(DIDCommType.profile.rawValue, body: body))
      #expect(Array(control.calls.suffix(1)) == expected)
    }

    let before = control.calls.count
    try await handler.handleMessage(
      envelope(
        DIDCommType.profile.rawValue,
        body: [
          "name": ["rev": 7, "value": "Ana"], "avatar": ["rev": 4, "jpeg": "bm90IGEganBlZw=="],
        ]))
    let after = control.calls.dropFirst(before)
    #expect(after.count == 1)
    guard case .applyPeerName(_, _, let name, _)? = after.first else {
      Issue.record("the name was dropped with the picture")
      return
    }
    #expect(name == ProfileName(rev: 7, value: "Ana"))

    conversationsByDid.set(Self.memberDid, nil)
    groups.stub { stubs in
      stubs.findGroupIdByMemberDid = { _ in "g1" }
      stubs.getOurGroupDid = { _ in Self.ourGroupDid }
    }
    messages.stub { stubs in
      stubs.findConversationByParticipantDid = { _ in nil }
      stubs.getConversationById = { _ in
        self.conversation("g1", .group, Self.ourGroupDid, Self.memberDid)
      }
    }
    let count = control.calls.count
    try await handler.handleMessage(
      envelope(
        DIDCommType.profile.rawValue, from: Self.memberDid,
        body: ["avatar": ["rev": 4, "jpeg": .string(jpeg)]]))
    #expect(control.calls.count == count)
  }

  @Test("should park a group-info until the roster names its sender and records the creator")
  func parksGroupInfoUntilTheRosterIsApplied() async throws {
    let pending = RecordingPendingGroupFrames()
    let parking = IncomingControlFrameHandler(
      sender: ControlFrameSender(messageRepository: messages, groupRepository: groups),
      repository: control, verification: verification, deletion: deletion,
      chatDelete: IncomingChatDeleteHandler(
        sender: ControlFrameSender(messageRepository: messages, groupRepository: groups),
        messages: messages, deletion: deletion, log: logSink.log(.chat)),
      clock: clock, pendingFrames: pending, log: logSink.log(.chat))
    let frame = envelope(
      DIDCommType.groupInfo.rawValue, from: Self.memberDid, body: validBody(.groupInfo))

    // The sender is not on the roster yet
    conversationsByDid.set(Self.memberDid, nil)
    groups.stub { stubs in
      stubs.findGroupIdByMemberDid = { _ in nil }
      stubs.getOurGroupDid = { _ in Self.ourGroupDid }
    }
    messages.stub { stubs in stubs.findConversationByParticipantDid = { _ in nil } }
    try await parking.handleMessage(frame)

    // The sender is a member, and the creator is not recorded
    groups.stub { stubs in stubs.findGroupIdByMemberDid = { _ in "g1" } }
    messages.stub { stubs in
      stubs.getConversationById = { _ in
        self.conversation("g1", .group, Self.ourGroupDid, Self.memberDid)
      }
    }
    control.stub { stubs in stubs.hasGroupCreator = { false } }
    try await parking.handleMessage(frame)

    #expect(pending.held.map(\.frame) == [frame, frame])
    #expect(control.calls.isEmpty)

    control.stub { stubs in stubs.hasGroupCreator = { true } }
    try await parking.handleMessage(frame)

    #expect(pending.held.count == 2)
    #expect(control.calls.count == 1)
  }

  @Test(
    "should not apply a group-info from a direct chat, for another group, or with no readable name")
  func refusesGroupInfo() async throws {
    givenDirect()
    let other: JSONValue = ["group_id": "g2", "name": ["rev": 7, "value": "Family"]]
    let blank: JSONValue = ["group_id": "g1", "name": ["rev": 7, "value": "  "]]

    for body in [validBody(.groupInfo), other, blank] {
      try await handler.handleMessage(
        envelope(DIDCommType.groupInfo.rawValue, body: body))
    }
    conversationsByDid.set(Self.memberDid, nil)
    groups.stub { stubs in
      stubs.findGroupIdByMemberDid = { _ in "g1" }
      stubs.getOurGroupDid = { _ in Self.ourGroupDid }
    }
    messages.stub { stubs in
      stubs.findConversationByParticipantDid = { _ in nil }
      stubs.getConversationById = { _ in
        self.conversation("g1", .group, Self.ourGroupDid, Self.memberDid)
      }
    }
    try await handler.handleMessage(
      envelope(DIDCommType.groupInfo.rawValue, from: Self.memberDid, body: other))

    #expect(control.calls.isEmpty)
  }

  // MARK: Fixtures

  /// What the handler's log line for a frame of `type` ends with once it read it.
  private func outcomeSuffix(of type: String) -> String {
    switch type {
    case DIDCommType.chatTimer.rawValue, DIDCommType.profile.rawValue,
      DIDCommType.groupInfo.rawValue:
      " adopted"
    case DIDCommType.reaction.rawValue, DIDCommType.pin.rawValue, DIDCommType.messageEdit.rawValue:
      " applied"
    case DIDCommType.contactConfirm.rawValue: " matched no code"
    case DIDCommType.messageDelete.rawValue: " erased 0, tombstoned 0"
    default: " read"
    }
  }

  private var controlTypes: [DIDCommType] {
    [.chatTimer, .reaction, .messageEdit, .messageDelete, .contactConfirm, .profile, .groupInfo]
  }

  private func givenDirect() {
    conversationsByDid.set(Self.peerDid, conversation("c1", .direct, Self.ourDid, Self.peerDid))
  }

  /// A body of `type` that its codec reads.
  private func validBody(_ type: DIDCommType) -> JSONValue {
    switch type {
    case .chatTimer: ["secs": 60, "rev": 1]
    case .reaction: reaction()
    case .messageEdit: ["id": "m1", "at": 2, "text": "edited"]
    case .messageDelete: ["ids": ["m1"]]
    case .profile: ["name": ["rev": 7, "value": "Ana"]]
    case .groupInfo: ["group_id": "g1", "name": ["rev": 7, "value": "Family"]]
    default: ["proof": "FDZ39TbvM-CrX9-y3CVHcJ4nWhleqWA_NMpH-hVYxO8"]
    }
  }

  /// What a handler logs for a frame it reads but cannot place.
  private static let notReachable =
    " from a sender that is not a party of a chat it may reach ignored"

  /// Handles `message`, and gives the lines it logged.
  private func handle(_ message: String) async throws -> [String] {
    let before = logSink.entries.count
    try await handler.handleMessage(message)
    return Array(logSink.messages.dropFirst(before))
  }

  private func reaction() -> JSONValue {
    ["id": "m1", "from": .string(Self.peerDid), "emoji": "👍", "at": 5]
  }

  private func envelope(
    _ type: String, from: String = IncomingControlFrameHandlerTests.peerDid, body: JSONValue?
  ) -> String {
    var json = JSONObject()
    json.put("id", "c931c079-0ffd-4efd-888f-e26a25d06957")
    json.put("type", type)
    json.put("from", from)
    json.put("to", JSONArray([Self.ourDid]))
    if let body { json["body"] = body }
    return json.serialized() ?? ""
  }

  private func conversation(
    _ id: String, _ type: ConversationType, _ ourDid: String, _ peerDid: String
  ) -> Conversation {
    Conversation(
      id: id, name: nil,
      participants: [
        Participant(
          userId: ourDid, displayName: "Me", avatarUrl: nil, role: .member, joinedAt: 0,
          isCurrentUser: true),
        Participant(
          userId: peerDid, displayName: "Peer", avatarUrl: nil, role: .member, joinedAt: 0,
          isCurrentUser: false),
      ],
      lastMessage: nil, unreadCount: 0, isPinned: false, createdAt: 0,
      updatedAt: 0, type: type, status: .active, avatarUrl: nil)
  }
}
