import Foundation
import GRDB
import NyxDomain
import NyxNavia
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxData
@testable import NyxFoundation
@testable import NyxPersistence

/// The tests of `WhistleRepositoryImplTests` on thread rebind (`docs/protocols/whistles.md`,
/// "Handshake messages").
extension WhistleRepositoryImplTests {
  // MARK: Thread rebind (`docs/protocols/whistles.md`, "Handshake messages")

  @Test("should move the organisation's messages and the participant with the ratchet pair")
  func rebindMovesPairMessagesThenParticipant() async throws {
    // Given an accepted thread with a message of the organisation and one of ours
    let row = try await givenActiveThread()
    try await storeThreadMessage(
      "theirs", wireId: "org-1", sender: WhistleRepositoryImplFixture.threadDid)
    try await storeThreadMessage(
      "ours", wireId: "own-1", sender: WhistleRepositoryImplFixture.whistleDid)
    // And a ratchet step that reads the thread when it moves the pair, and again once the writes
    // that go with it have run
    let timeline = Timeline()
    let conversations = storage.conversations
    let storage = self.storage
    @Sendable func look(_ step: String) async {
      let participant = try? await conversations.getConversationById(
        WhistleRepositoryImplFixture.conversationId
      )
      .map { ConversationMapper.toDomainModel($0) }?.participants
        .first { !$0.isCurrentUser }?.userId
      let senders = try? await storage.database.read { db in
        try String.fetchAll(db, sql: "SELECT wire_sender_id FROM messages ORDER BY id")
      }
      timeline.record("\(step) \(participant ?? "?") \((senders ?? []).joined(separator: " "))")
    }
    navia.stub {
      $0.rebindRatchetPeer = { _, _, _, _, alongside in
        await look("ratchet")
        do { try await alongside() } catch { return .error(.generalError(message: "no")) }
        await look("alongside")
        return .success(())
      }
    }

    // When the organisation moves it to a new DID, inside the ratchet
    let result = try await repository.handleWhistleRebind(
      messageJson: WhistleRepositoryImplFixture.rebindJson())

    // Then the pair moves while the messages and the participant still name the old DID, and the
    // writes that go with it run inside that step, which is what lets a failure of any of them
    // undo the pair (the messages by id: ours, theirs)
    #expect(
      timeline.events == [
        "ratchet \(WhistleRepositoryImplFixture.threadDid) \(WhistleRepositoryImplFixture.whistleDid) \(WhistleRepositoryImplFixture.threadDid)",
        "alongside \(WhistleRepositoryImplFixture.newThreadDid) \(WhistleRepositoryImplFixture.whistleDid) \(WhistleRepositoryImplFixture.newThreadDid)",
      ])
    #expect(
      navia.calls.filter { if case .rebindRatchetPeer = $0 { true } else { false } } == [
        .rebindRatchetPeer(
          ourDid: WhistleRepositoryImplFixture.whistleDid,
          oldPeerDid: WhistleRepositoryImplFixture.threadDid,
          newPeerDid: WhistleRepositoryImplFixture.newThreadDid, bundle: testInviterBundle)
      ])
    // The participant is the new DID, ours is unchanged, and nothing else of the row moved
    var moved = row
    moved.participants = ConversationMapper.serializeParticipants(
      try await conversation(WhistleRepositoryImplFixture.conversationId).participants.map {
        participant in
        var participant = participant
        if !participant.isCurrentUser {
          participant.userId = WhistleRepositoryImplFixture.newThreadDid
        }
        return participant
      })
    try await expectUntouched(moved)
    let rows = try await threadMessages()
    #expect(rows.first { $0.id == "theirs" }?.senderId == WhistleRepositoryImplFixture.newThreadDid)
    #expect(
      rows.first { $0.id == "theirs" }?.wireSenderId == WhistleRepositoryImplFixture.newThreadDid)
    #expect(rows.first { $0.id == "ours" }?.senderId == WhistleRepositoryImplFixture.whistleDid)
    #expect(rows.first { $0.id == "ours" }?.wireSenderId == WhistleRepositoryImplFixture.whistleDid)
    // Nothing to show: no notification result, no line in the thread, no flush
    #expect(result == .unchanged)
    #expect(rows.count == 2)
    #expect(flushedConversations().isEmpty)
  }

  @Test("should apply a rebind with members it does not know, to a muted and hidden whistle too")
  func rebindIgnoresUnknownMembers() async throws {
    try await givenActiveThread(isMuted: true)

    let result = try await repository.handleWhistleRebind(
      messageJson: WhistleRepositoryImplFixture.rebindJson(extraBodyMember: true))

    #expect(result == .unchanged)
    #expect(try await organisationDid() == WhistleRepositoryImplFixture.newThreadDid)
  }

  @Test("should apply a rebind when no directory is cached, since it cannot name the opener DID")
  func rebindWithoutACachedDirectory() async throws {
    // The default: the directory stream yields nothing known
    try await givenActiveThread()

    _ = try await repository.handleWhistleRebind(
      messageJson: WhistleRepositoryImplFixture.rebindJson())

    #expect(try await organisationDid() == WhistleRepositoryImplFixture.newThreadDid)
    // And the check never asks the mediator for the entry: it reads the cache only
    #expect(!orgDirectory.calls.contains(.getOrganization(id: WhistleRepositoryImplFixture.orgId)))
  }

  @Test("should refuse a rebind that did not come inside the ratchet, and write nothing")
  func rebindRefusesWhatIsNotInTheRatchet() async throws {
    let row = try await givenActiveThread()
    try await storeThreadMessage(
      "theirs", wireId: "org-1", sender: WhistleRepositoryImplFixture.threadDid)

    // A bare frame proves nothing about the session, and so does a document with no channel
    for channel in [InboundChannel.bare, nil] {
      _ = try await repository.handleWhistleRebind(
        messageJson: WhistleRepositoryImplFixture.rebindJson(channel: channel))
    }

    try await expectRebindRefused(row)
  }

  @Test("should refuse a rebind from a DID that is not the organisation's participant")
  func rebindRefusesOtherSenders() async throws {
    let row = try await givenActiveThread()
    try await storeThreadMessage(
      "theirs", wireId: "org-1", sender: WhistleRepositoryImplFixture.threadDid)

    // The opener DID, a stranger, and the whistle's own DID as the sender
    for from in [
      WhistleRepositoryImplFixture.openerDid, WhistleRepositoryImplFixture.otherDid,
      WhistleRepositoryImplFixture.whistleDid,
    ] {
      _ = try await repository.handleWhistleRebind(
        messageJson: WhistleRepositoryImplFixture.rebindJson(from: from))
    }

    try await expectRebindRefused(row)
  }

  @Test("should refuse a rebind addressed to another account than the whistle's own")
  func rebindRefusesOtherRecipients() async throws {
    let row = try await givenActiveThread()

    for to in [WhistleRepositoryImplFixture.secondWhistleDid, nil] {
      _ = try await repository.handleWhistleRebind(
        messageJson: WhistleRepositoryImplFixture.rebindJson(to: to))
    }

    try await expectRebindRefused(row)
  }

  @Test("should refuse a rebind for a whistle that is closed or still pending")
  func rebindRefusesClosedAndPending() async throws {
    // A closed one has retired its link and takes nothing more
    let closed = try await givenActiveThread(status: .closed)
    _ = try await repository.handleWhistleRebind(
      messageJson: WhistleRepositoryImplFixture.rebindJson())
    try await expectRebindRefused(closed)

    // A pending one has the shared opener DID as its organisation participant, which no thread
    // DID is
    let pending = WhistleRepositoryImplFixture.pendingEntity(
      conversationId: WhistleRepositoryImplFixture.secondConversationId,
      whistleDid: WhistleRepositoryImplFixture.secondWhistleDid,
      status: .pending)
    try await storage.conversations.insertConversation(pending)
    _ = try await repository.handleWhistleRebind(
      messageJson: WhistleRepositoryImplFixture.rebindJson(
        from: WhistleRepositoryImplFixture.openerDid,
        to: WhistleRepositoryImplFixture.secondWhistleDid))
    try await expectUntouched(pending)
    #expect(!ratchetMoves())
  }

  @Test("should refuse a rebind for a thread no whistle of ours has, or that is a direct chat")
  func rebindRefusesUnknownThreads() async throws {
    // Nothing resolves the sender
    _ = try await repository.handleWhistleRebind(
      messageJson: WhistleRepositoryImplFixture.rebindJson())
    // The same DID in a direct chat is no whistle
    let direct = WhistleRepositoryImplFixture.directRow()
    try await storage.conversations.insertConversation(direct)

    _ = try await repository.handleWhistleRebind(
      messageJson: WhistleRepositoryImplFixture.rebindJson())

    try await expectUntouched(direct)
    #expect(!ratchetMoves())
  }

  @Test("should refuse a new thread DID that is not a well-formed did:peer:2, or that is missing")
  func rebindRefusesBadThreadDids() async throws {
    let row = try await givenActiveThread()

    for did in [
      "not-a-did", "did:peer:2.Ez6LSnew thread", "did:peer:2",
      "did:peer:2.Ez" + String(repeating: "a", count: 2_100),
      nil,
    ] {
      _ = try await repository.handleWhistleRebind(
        messageJson: WhistleRepositoryImplFixture.rebindJson(newThreadDid: did))
    }

    try await expectRebindRefused(row)
  }

  @Test("should refuse a new thread DID that is ours, the old one, the opener's or a server's")
  func rebindRefusesDidsThatBelongElsewhere() async throws {
    let row = try await givenActiveThread()
    mediatorDids.did = "did:peer:2.Ez6LSserver"
    // The directory's DID for the organisation, which every whistle to it shares
    cacheDirectory()

    for did in [
      WhistleRepositoryImplFixture.whistleDid, WhistleRepositoryImplFixture.threadDid,
      WhistleRepositoryImplFixture.openerDid, WhistleRepositoryImplFixture.mediatorDid,
      "did:peer:2.Ez6LSserver",
    ] {
      _ = try await repository.handleWhistleRebind(
        messageJson: WhistleRepositoryImplFixture.rebindJson(newThreadDid: did))
    }

    try await expectRebindRefused(row)
  }

  @Test("should refuse a new thread DID another conversation or a group member already has")
  func rebindRefusesDidsInUse() async throws {
    let row = try await givenActiveThread()
    let direct = conversationRecord(
      id: "direct-1",
      participants: [
        participant("did:peer:2.Ez6LSmine", "", isCurrentUser: true),
        participant(WhistleRepositoryImplFixture.newThreadDid, "Ana", isCurrentUser: false),
      ])
    try await storage.conversations.insertConversation(direct)
    _ = try await repository.handleWhistleRebind(
      messageJson: WhistleRepositoryImplFixture.rebindJson())
    try await expectRebindRefused(row)

    // The DID a contact moved away from
    try await storage.conversations.deleteConversationById("direct-1")
    var moved = participant("did:peer:2.Ez6LSmoved", "Ana", isCurrentUser: false)
    moved.formerDid = WhistleRepositoryImplFixture.newThreadDid
    try await storage.conversations.insertConversation(
      conversationRecord(
        id: "direct-2",
        participants: [participant("did:peer:2.Ez6LSmine", "", isCurrentUser: true), moved]))
    _ = try await repository.handleWhistleRebind(
      messageJson: WhistleRepositoryImplFixture.rebindJson())
    try await expectRebindRefused(row)

    // A member of a group whose participants do not list it yet
    try await storage.conversations.deleteConversationById("direct-2")
    _ = try await storage.groupMembers.insertMember(
      GroupMemberRecord(
        groupId: "group-1", groupDid: WhistleRepositoryImplFixture.newThreadDid, displayName: "Ana",
        addedAt: 0))
    _ = try await repository.handleWhistleRebind(
      messageJson: WhistleRepositoryImplFixture.rebindJson())
    try await expectRebindRefused(row)
  }

  @Test("should refuse a rebind whose bundle is missing or does not decode")
  func rebindRefusesBadBundles() async throws {
    let row = try await givenActiveThread()
    let whole = testInviterBundle.encoded()
    func without(_ name: String) -> JSONValue {
      var object = whole
      object[name] = nil
      return .object(object)
    }

    for rk: JSONValue? in [
      nil, .null, .string("x"), .object(JSONObject(["ik": whole["ik"] ?? .null])),
      .object(JSONObject(["ik": .string("short"), "otk": .string("short")])),
      .object(JSONObject(["ik": .integer(7), "otk": whole["otk"] ?? .null])),
      // A version-1 bundle has no kem, and a bundle needs its capability byte
      without("kem"), without("caps"),
    ] {
      _ = try await repository.handleWhistleRebind(
        messageJson: WhistleRepositoryImplFixture.rebindJson(rk: .some(rk)))
    }

    try await expectRebindRefused(row)
  }

  @Test("should refuse a rebind with no body, a body that is not an object, or no sender")
  func rebindRefusesUnreadableMessages() async throws {
    let row = try await givenActiveThread()

    for json in [
      WhistleRepositoryImplFixture.rebindJson(body: .some(nil)),
      WhistleRepositoryImplFixture.rebindJson(body: .some("just some text")),
      WhistleRepositoryImplFixture.rebindJson(from: nil), "{not json",
    ] {
      _ = try await repository.handleWhistleRebind(messageJson: json)
    }

    try await expectRebindRefused(row)
  }

  @Test("a refused rebind logs a fixed line and no DID")
  func rebindRefusalLogsNoDid() async throws {
    try await givenActiveThread()

    _ = try await repository.handleWhistleRebind(
      messageJson: WhistleRepositoryImplFixture.rebindJson(
        newThreadDid: WhistleRepositoryImplFixture.threadDid))
    _ = try await repository.handleWhistleRebind(
      messageJson: WhistleRepositoryImplFixture.rebindJson(channel: InboundChannel.bare))

    #expect(
      logs.messages(at: .warning) == [
        "Whistle rebind dropped: did already in use",
        "Whistle rebind dropped: not inside the ratchet",
      ])
  }

  @Test("an applied rebind logs a fixed line and no DID")
  func rebindLogsNoDid() async throws {
    try await givenActiveThread()

    _ = try await repository.handleWhistleRebind(
      messageJson: WhistleRepositoryImplFixture.rebindJson())

    let lines = logs.messages(at: .info)
    #expect(lines.contains("Whistle thread moved to a new DID"))
    #expect(lines.allSatisfy { !$0.contains("did:") })
  }

  @Test("a busy database under the move is thrown as itself, so the frame is not counted against")
  func rebindMeetsABusyDatabase() async throws {
    _ = try await givenActiveThread()
    navia.stub {
      $0.rebindRatchetPeer = { _, _, _, _, _ in
        .error(.generalError(message: "no", cause: DatabaseBusyError()))
      }
    }

    await #expect(throws: DatabaseBusyError.self) {
      _ = try await repository.handleWhistleRebind(
        messageJson: WhistleRepositoryImplFixture.rebindJson())
    }
  }

  @Test("a ratchet step that fails leaves the thread alone, and the failure reaches the journal")
  func rebindRatchetFailureIsRethrown() async throws {
    let row = try await givenActiveThread()
    try await storeThreadMessage(
      "theirs", wireId: "org-1", sender: WhistleRepositoryImplFixture.threadDid)
    navia.stub { $0.rebindRatchetPeer = { _, _, _, _, _ in .error(.generalError(message: "no")) } }

    // The inbound journal keeps the frame PENDING and runs it again
    await #expect(throws: RatchetSessionNotStartedError.self) {
      _ = try await repository.handleWhistleRebind(
        messageJson: WhistleRepositoryImplFixture.rebindJson())
    }

    // The ratchet step ran and failed: the messages and the participant were not touched
    try await expectUntouched(row)
    #expect(
      try await threadMessages().map(\.wireSenderId) == [WhistleRepositoryImplFixture.threadDid])
    #expect(
      logs.messages(at: .error) == [
        "Exception while handling a whistle rebind: RatchetSessionNotStartedError"
      ])
  }

  @Test("a rebind whose bundle the engine refuses is dropped and leaves the thread alone")
  func rebindRefusedBundleIsDropped() async throws {
    let row = try await givenActiveThread()
    navia.stub {
      $0.rebindRatchetPeer = { _, _, _, _, _ in
        .error(.validationError(message: "The ratchet bundle was refused"))
      }
    }

    let result = try await repository.handleWhistleRebind(
      messageJson: WhistleRepositoryImplFixture.rebindJson())

    #expect(result == .unchanged)
    try await expectUntouched(row)
    #expect(logs.messages(at: .warning).contains("Whistle rebind dropped: bundle refused"))
    #expect(logs.messages(at: .error).isEmpty)
  }

  @Test("a cancellation carried in the ratchet step's result is rethrown, not mapped to a failure")
  func rebindCancellationInTheResult() async throws {
    // Given a move that ends in the wrapped form the Navia repository answers a cancelled caller
    // with, while this task itself is not cancelled
    let row = try await givenActiveThread()
    try await storeThreadMessage(
      "theirs", wireId: "org-1", sender: WhistleRepositoryImplFixture.threadDid)
    navia.stub {
      $0.rebindRatchetPeer = { _, _, _, _, _ in
        .error(.generalError(message: "cancelled", cause: CancellationError()))
      }
    }

    // Then it is the cancellation that reaches the caller, with no log line and nothing moved
    await #expect(throws: CancellationError.self) {
      _ = try await repository.handleWhistleRebind(
        messageJson: WhistleRepositoryImplFixture.rebindJson())
    }
    try await expectUntouched(row)
    #expect(
      try await threadMessages().map(\.wireSenderId) == [WhistleRepositoryImplFixture.threadDid])
    #expect(logs.messages(at: .error).isEmpty)
  }

  @Test("a task cancelled while the ratchet pair moves is not told the move failed")
  func rebindCancelledTask() async throws {
    try await givenActiveThread()
    // The move itself answers a plain failure, as a call that ignores cancellation does
    navia.stub {
      $0.rebindRatchetPeer = { _, _, _, _, _ in
        withUnsafeCurrentTask { $0?.cancel() }
        return .error(.generalError(message: "refused"))
      }
    }

    await #expect(throws: CancellationError.self) {
      _ = try await repository.handleWhistleRebind(
        messageJson: WhistleRepositoryImplFixture.rebindJson())
    }
    #expect(logs.messages(at: .error).isEmpty)
  }

  @Test("a redelivery of a rebind that was fully applied is a no-op, and calls the ratchet once")
  func rebindReplayAfterApplyIsANoOp() async throws {
    try await givenActiveThread()
    try await storeThreadMessage(
      "theirs", wireId: "org-1", sender: WhistleRepositoryImplFixture.threadDid)
    let json = WhistleRepositoryImplFixture.rebindJson()
    _ = try await repository.handleWhistleRebind(messageJson: json)
    let applied = try await threadMessages()

    // The mediator hands the frame over again, and the organisation sends the identical rebind in
    // a frame of its own: from the old DID, which is an unknown peer now
    let first = try await repository.handleWhistleRebind(messageJson: json)
    let second = try await repository.handleWhistleRebind(
      messageJson: WhistleRepositoryImplFixture.rebindJson())

    #expect(first == .unchanged && second == .unchanged)
    #expect(try await organisationDid() == WhistleRepositoryImplFixture.newThreadDid)
    #expect(try await threadMessages() == applied)
    #expect(ratchetMoveCount() == 1)
  }

  @Test("a rebind whose participant write failed is undone whole, and its redelivery finishes it")
  func rebindReplayAfterAFailureCompletes() async throws {
    // Given the write of the participant refused, as a database that cannot take it refuses, over
    // a real ratchet session
    let scene = try await givenRebindScene()
    let row = try #require(
      try await storage.conversations.getConversationById(
        WhistleRepositoryImplFixture.conversationId))
    try await storeThreadMessage(
      "theirs", wireId: "org-1", sender: WhistleRepositoryImplFixture.threadDid)
    try await storage.failWrites(
      "participants", on: "conversations", event: "UPDATE OF participants", message: "disk full")
    let json = WhistleRepositoryImplFixture.rebindJson(
      bundle: try await scene.next.service.mintBundle(ourDid: scene.next.did))

    await #expect(throws: (any Error).self) {
      _ = try await repository.handleWhistleRebind(messageJson: json)
    }

    // Then the messages moved with the participant's write and rolled back with it, and so did
    // the pair
    try await expectUntouched(row)
    #expect(
      try await threadMessages().map(\.wireSenderId) == [WhistleRepositoryImplFixture.threadDid])
    #expect(ratchetMoveCount() == 1)
    #expect(
      try await storage.ratchet.sessionCount(
        ourDid: WhistleRepositoryImplFixture.whistleDid,
        peerDid: WhistleRepositoryImplFixture.threadDid)
        == 1)
    #expect(
      try await storage.ratchet.sessionCount(
        ourDid: WhistleRepositoryImplFixture.whistleDid,
        peerDid: WhistleRepositoryImplFixture.newThreadDid) == 0)

    // And the redelivery starts from the participant that is still the old one
    try await storage.stopFailing("participants")
    let result = try await repository.handleWhistleRebind(messageJson: json)
    #expect(result == .unchanged)
    #expect(try await organisationDid() == WhistleRepositoryImplFixture.newThreadDid)
    #expect(
      try await threadMessages().map(\.wireSenderId) == [WhistleRepositoryImplFixture.newThreadDid])
    #expect(ratchetMoveCount() == 2)
    #expect(
      try await storage.ratchet.sessionCount(
        ourDid: WhistleRepositoryImplFixture.whistleDid,
        peerDid: WhistleRepositoryImplFixture.threadDid)
        == 0)
    #expect(
      try await storage.ratchet.sessionCount(
        ourDid: WhistleRepositoryImplFixture.whistleDid,
        peerDid: WhistleRepositoryImplFixture.newThreadDid) == 1)
  }

  @Test("a close that lands while the ratchet pair moves keeps the thread closed on its old DID")
  func rebindReadsTheThreadInsideTheTransaction() async throws {
    // Given a close that lands between the checks and the writes
    let row = try await givenActiveThread()
    try await storeThreadMessage(
      "theirs", wireId: "org-1", sender: WhistleRepositoryImplFixture.threadDid)
    let conversations = storage.conversations
    navia.stub {
      $0.rebindRatchetPeer = { _, _, _, _, alongside in
        try? await conversations.updateStatus(
          conversationId: WhistleRepositoryImplFixture.conversationId,
          status: ConversationStatus.closed.rawValue)
        do {
          try await alongside()
          return .success(())
        } catch {
          return .error(.generalError(message: "the move was undone"))
        }
      }
    }

    // When
    let result = try await repository.handleWhistleRebind(
      messageJson: WhistleRepositoryImplFixture.rebindJson())

    // Then neither the messages nor the participant moved
    var closed = row
    closed.status = ConversationStatus.closed.rawValue
    try await expectUntouched(closed)
    #expect(
      try await threadMessages().map(\.wireSenderId) == [WhistleRepositoryImplFixture.threadDid])
    #expect(result == .unchanged)
  }
}
