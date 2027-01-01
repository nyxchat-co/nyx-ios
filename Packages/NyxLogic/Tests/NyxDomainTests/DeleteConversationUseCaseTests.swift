import NyxFoundation
import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// The chats named here are not set up on this device.
private struct NotSetUp: ChatSetupDirectory {
  var ids: Set<String> = []

  func observe(_ conversationId: String) -> AsyncStream<ChatSetup?> { AsyncStream { $0.finish() } }

  func observeNotReady() -> AsyncStream<Set<String>> { AsyncStream { $0.finish() } }

  func isNotReady(_ conversationId: String) async -> Bool { ids.contains(conversationId) }
}

/// `DeleteConversationUseCase`: nyx-android's `DeleteConversationUseCaseTest`.
///
/// Android's `GroupRepository.leaveGroup` answers a `kotlin.Result`; the iOS port answers an
/// `AppResult`, so a failed leave is an `AppError` here.
@Suite(.timeLimit(.minutes(1)))
struct DeleteConversationUseCaseTests {
  private let messageRepository = FakeMessageRepository()
  private let groupRepository = FakeGroupRepository()
  private let whistleRepository = FakeWhistleRepository()
  private let messageDeletion = FakeMessageDeletionRepository()
  private let useCase: DeleteConversationUseCase

  init() {
    useCase = DeleteConversationUseCase(
      messageRepository: messageRepository, groupRepository: groupRepository,
      whistleRepository: whistleRepository, messageDeletion: messageDeletion,
      flush: FlushControlOutboxUseCase(repository: FakeControlOutboxRepository()),
      setups: NotSetUp())
  }

  private func conversation(_ type: ConversationType, _ status: ConversationStatus) -> Conversation
  {
    Conversation(
      id: "c-1", name: "Ana", participants: [], lastMessage: nil, unreadCount: 0,
      isPinned: false, createdAt: 0, updatedAt: 0, type: type, status: status,
      avatarUrl: nil)
  }

  private func givenConversation(_ type: ConversationType, _ status: ConversationStatus) {
    let found = conversation(type, status)
    messageRepository.stub { stubs in stubs.getConversationById = { _ in found } }
    groupRepository.stub { stubs in stubs.getOurGroupDid = { _ in "did:key:zOurs" } }
  }

  private var leftoversCleared: [FakeMessageDeletionRepository.Call] {
    messageDeletion.calls.filter { call in
      if case .clearLeftovers = call { true } else { false }
    }
  }

  private func group(_ status: ConversationStatus) -> Conversation {
    Conversation(
      id: "group-1", name: "Team", participants: [], lastMessage: nil, unreadCount: 0,
      isPinned: false, createdAt: 0, updatedAt: 0, type: .group, status: status,
      avatarUrl: nil)
  }

  /// The group's row, read by read: `first` once, then each of `rest`, the last one for good.
  private func givenGroup(_ first: ConversationStatus, _ rest: ConversationStatus...) {
    let reads = Replies(group(first), then: rest.map(group))
    messageRepository.stub { stubs in
      stubs.getConversationById = { $0 == "group-1" ? reads.next() : nil }
    }
  }

  private func givenOurGroupDid(_ did: String?) {
    groupRepository.stub { stubs in
      stubs.getOurGroupDid = { $0 == "group-1" ? did : nil }
    }
  }

  private func givenLeave(_ result: AppResult<GroupFanOutResult>) {
    groupRepository.stub { stubs in stubs.leaveGroup = { _ in result } }
  }

  private var leaves: [FakeGroupRepository.Call] {
    groupRepository.calls.filter { call in
      if case .leaveGroup = call { true } else { false }
    }
  }

  private var deletes: [FakeMessageRepository.Call] {
    messageRepository.calls.filter { call in
      if case .deleteConversation = call { true } else { false }
    }
  }

  @Test("should delete conversation and return Success when repository succeeds")
  func deletes() async throws {
    let result = try await useCase("conversation-1")

    #expect(result == .success)
    #expect(deletes == [.deleteConversation("conversation-1")])
  }

  @Test("the blobs of a chat with an account of its own are asked for before the chat goes")
  func ownLaneBlobsGoFirst() async throws {
    givenConversation(.direct, .active)
    messageDeletion.stub { stubs in
      stubs.leftoversOf = { _ in
        ConversationLeftovers(blobIds: ["blob-1"], hadUnread: false, ownLane: true)
      }
    }
    let deletion = messageDeletion
    messageRepository.stub { stubs in
      stubs.deleteConversation = { _ in
        #expect(
          deletion.calls.contains { if case .clearLeftovers = $0 { true } else { false } })
      }
    }

    #expect(try await useCase("c-1", forEveryone: true) == .success)

    #expect(leftoversCleared.count == 1)
  }

  @Test("should return Error without touching repository when id is blank")
  func blankId() async throws {
    let result = try await useCase("   ")

    #expect(result == .error(errorType: "BlankConversationId"))
    #expect(messageRepository.calls.isEmpty)
    #expect(groupRepository.calls.isEmpty)
  }

  @Test("should return Error naming only the failure's type when repository throws")
  func repositoryThrows() async throws {
    // Given - The failure's text names a DID
    messageRepository.stub { stubs in
      stubs.deleteConversation = { _ in throw TestFailure("no conversation for did:peer:2.Ez6LSbob")
      }
    }

    let result = try await useCase("conversation-1")

    // Then - The error carries the type, never the text
    #expect(result == .error(errorType: "TestFailure"))
    #expect(!"\(result)".contains("did:"))
    #expect(!"\(result)".contains("no conversation"))
  }

  // MARK: Groups (docs/protocols/groups.md, "Leaving and removal")

  @Test("should leave an active group before deleting it")
  func leavesFirst() async throws {
    // An ACTIVE group we are in.
    givenGroup(.active)
    givenOurGroupDid("did:key:zOurs")
    let messages = messageRepository
    groupRepository.stub { stubs in
      stubs.leaveGroup = { _ in
        // Nothing is deleted before the leave.
        #expect(!messages.calls.contains(.deleteConversation("group-1")))
        return .success(GroupFanOutResult(sent: 2, queued: 0))
      }
    }

    let result = try await useCase("group-1")

    // The leave, with its outbox, goes first, and only then the local delete.
    #expect(result == .success)
    #expect(leaves == [.leaveGroup(groupId: "group-1")])
    #expect(deletes == [.deleteConversation("group-1")])
  }

  @Test(
    "a group we administer goes to the member picked, or to the longest standing one who can",
    arguments: [
      (nil, true, true, "did:a"), ("did:b", true, true, "did:b"), (nil, false, true, nil),
      (nil, true, false, nil),
    ] as [(String?, Bool, Bool, String?)], [false, true])
  func handsTheGroupOn(
    _ row: (chosen: String?, isUs: Bool, onMainDevice: Bool, heir: String?), forEveryone: Bool
  ) async throws {
    givenConversation(.group, .active)
    givenLeave(.success(GroupFanOutResult(sent: 2, queued: 0)))
    let admin = GroupAdmin(
      isUs: row.isUs, successors: ["did:a", "did:b"], onMainDevice: row.onMainDevice)
    groupRepository.stub { stubs in stubs.observeGroupAdmin = { _ in TestStreams.of(admin) } }

    let result = try await useCase(
      DeleteConversationUseCase.Params(
        conversationId: "c-1", forEveryone: forEveryone, successor: row.chosen))

    #expect(result == .success)
    let left: FakeGroupRepository.Call =
      if let heir = row.heir {
        .handGroupTo(groupId: "c-1", successor: heir)
      } else if forEveryone {
        .leaveGroupErasing(groupId: "c-1")
      } else {
        .leaveGroup(groupId: "c-1")
      }
    #expect(groupRepository.calls.contains(left))
  }

  @Test(
    "a linked device leaves a group it administers to the main device", arguments: [false, true])
  func adminOnMainDevice(forEveryone: Bool) async throws {
    givenConversation(.group, .active)
    givenLeave(.error(GroupFailure.adminOnMainDevice.appError))

    let result = try await useCase("c-1", forEveryone: forEveryone)

    #expect(result == .adminOnMainDevice)
    #expect(deletes.isEmpty)
  }

  @Test("should keep an active group, history included, when it cannot be left")
  func keepsGroupWhenLeaveFails() async throws {
    // The leave fails before anything committed: the group is still ours and ACTIVE.
    givenGroup(.active)
    givenOurGroupDid("did:key:zOurs")
    givenLeave(.error(.generalError(message: "leave refused for did:key:zOurs")))

    let result = try await useCase("group-1")

    // The error names the leave's failure by type only
    #expect(result == .error(errorType: "GeneralError"))
    #expect(!"\(result)".contains("did:"))
    #expect(deletes.isEmpty)
  }

  @Test("should name a refused leave by the refusal's type")
  func namesRefusedLeave() async throws {
    // Given - The repository refuses the leave
    givenGroup(.active)
    givenOurGroupDid("did:key:zOurs")
    givenLeave(.error(GroupFailure.notActiveGroup.appError))

    let result = try await useCase("group-1")

    // Then - The type says what happened
    #expect(result == .error(errorType: "NotActiveGroup"))
    #expect(deletes.isEmpty)
  }

  @Test("should delete a group whose leave committed even when its leave reported a failure")
  func deletesCommittedLeave() async throws {
    // The first read sees an ACTIVE group; once the leave ran it is CLOSED.
    givenGroup(.active, .closed)
    givenOurGroupDid("did:key:zOurs")
    givenLeave(.error(.generalError(message: "socket")))

    let result = try await useCase("group-1")

    #expect(result == .success)
    #expect(deletes == [.deleteConversation("group-1")])
  }

  @Test("should delete a closed group without leaving it again")
  func closedGroup() async throws {
    // A group we already left.
    givenGroup(.closed)

    let result = try await useCase("group-1")

    #expect(result == .success)
    #expect(leaves.isEmpty)
    #expect(deletes == [.deleteConversation("group-1")])
  }

  @Test("should delete an active group we hold no member record for without leaving it")
  func noMemberRecord() async throws {
    // An ACTIVE group conversation with no member row of ours: nothing to leave.
    givenGroup(.active)
    givenOurGroupDid(nil)

    let result = try await useCase("group-1")

    #expect(result == .success)
    #expect(leaves.isEmpty)
    #expect(deletes == [.deleteConversation("group-1")])
  }

  // MARK: For everyone

  @Test(
    "should ask the other side only where a request can reach it, and delete here in every case",
    arguments: [
      (ConversationType.direct, ConversationStatus.active, true),
      (.direct, .pending, false),
      (.direct, .closed, false),
      (.noteToSelf, .active, false),
      (.group, .closed, false),
    ])
  func forEveryoneWhereOffered(type: ConversationType, status: ConversationStatus, asked: Bool)
    async throws
  {
    givenConversation(type, status)

    let result = try await useCase("c-1", forEveryone: true)

    #expect(result == .success)
    #expect(
      messageRepository.calls.filter { call in
        if case .deleteConversationForEveryone = call { true } else { false }
      }.count == (asked ? 1 : 0))
    #expect(deletes.count == (asked ? 0 : 1))
    if asked { await waitUntil { leftoversCleared.count == 1 } }
    #expect(leftoversCleared.count == (asked ? 1 : 0))
    #expect(whistleRepository.calls.isEmpty)
  }

  @Test("a direct chat deleted for everyone names our DID in it as what the person acted in")
  func deleteForEveryoneNamesTheChat() async throws {
    let outbox = FakeControlOutboxRepository()
    var chat = conversation(.direct, .active)
    chat.participants = [
      Participant(
        userId: "did:key:zOurs", displayName: "", avatarUrl: nil, role: .member, joinedAt: 0,
        isCurrentUser: true)
    ]
    let found = chat
    messageRepository.stub { stubs in stubs.getConversationById = { _ in found } }
    let useCase = DeleteConversationUseCase(
      messageRepository: messageRepository, groupRepository: groupRepository,
      whistleRepository: whistleRepository, messageDeletion: messageDeletion,
      flush: FlushControlOutboxUseCase(repository: outbox), setups: NotSetUp())

    _ = try await useCase("c-1", forEveryone: true)

    #expect(await waitUntil { outbox.flushCount == 1 })
    #expect(outbox.calls == [.flushActedIn("did:key:zOurs")])
  }

  @Test(
    "a group that is not set up here is deleted here only, with no leave", arguments: [false, true])
  func notSetUpGroupIsNotLeft(forEveryone: Bool) async throws {
    givenConversation(.group, .active)
    let useCase = DeleteConversationUseCase(
      messageRepository: messageRepository, groupRepository: groupRepository,
      whistleRepository: whistleRepository, messageDeletion: messageDeletion,
      flush: FlushControlOutboxUseCase(repository: FakeControlOutboxRepository()),
      setups: NotSetUp(ids: ["c-1"]))

    let result = try await useCase("c-1", forEveryone: forEveryone)

    #expect(result == .success)
    #expect(groupRepository.calls.isEmpty)
    #expect(deletes == [.deleteConversation("c-1")])
  }

  @Test("should delete a direct chat for this phone only when the person did not tick the box")
  func localDeleteAsksNobody() async throws {
    givenConversation(.direct, .active)

    let result = try await useCase("c-1")

    #expect(result == .success)
    #expect(deletes == [.deleteConversation("c-1")])
    #expect(messageDeletion.calls.isEmpty)
  }

  @Test("should read the blobs of a direct chat before its rows go, then clear them after")
  func clearsLeftoversAfterTheDelete() async throws {
    givenConversation(.direct, .active)
    let leftovers = ConversationLeftovers(blobIds: ["blob-1"], hadUnread: true)
    messageDeletion.stub { stubs in stubs.leftoversOf = { _ in leftovers } }

    _ = try await useCase("c-1", forEveryone: true)

    await waitUntil { leftoversCleared.count == 1 }
    #expect(
      messageDeletion.calls == [
        .leftoversOf(conversationId: "c-1"),
        .clearLeftovers(conversationId: "c-1", leftovers: leftovers, withdrawNotifications: false),
      ])
  }

  @Test("should leave an active group with erase on and then delete it")
  func groupForEveryone() async throws {
    givenConversation(.group, .active)
    givenLeave(.success(GroupFanOutResult(sent: 2, queued: 0)))

    let result = try await useCase("c-1", forEveryone: true)

    #expect(result == .success)
    #expect(groupRepository.calls.contains(.leaveGroupErasing(groupId: "c-1")))
    #expect(!groupRepository.calls.contains(.leaveGroup(groupId: "c-1")))
    #expect(deletes == [.deleteConversation("c-1")])
  }

  @Test("should keep a group whose erasing leave failed")
  func groupLeaveFails() async throws {
    givenConversation(.group, .active)
    givenLeave(.error(.generalError(message: "leave refused")))

    let result = try await useCase("c-1", forEveryone: true)

    #expect(result == .error(errorType: "GeneralError"))
    #expect(deletes.isEmpty)
  }

  @Test(
    "should delete a whistle only after its organisation took the request",
    arguments: [ConversationStatus.pending, .active])
  func whistleErased(status: ConversationStatus) async throws {
    givenConversation(.whistle, status)
    whistleRepository.stub { stubs in stubs.eraseAtOrganisation = { _ in .success(()) } }

    let result = try await useCase("c-1", forEveryone: true)

    #expect(result == .success)
    #expect(whistleRepository.calls == [.eraseAtOrganisation(conversationId: "c-1")])
    // Both are done when the result is: nothing is left running behind it
    #expect(leftoversCleared.count == 1)
    #expect(deletes == [.deleteConversation("c-1")])
  }

  @Test(
    "should not report success for a whistle whose local delete failed after the organisation answered"
  )
  func whistleLocalDeleteFails() async throws {
    givenConversation(.whistle, .active)
    whistleRepository.stub { stubs in stubs.eraseAtOrganisation = { _ in .success(()) } }
    messageRepository.stub { stubs in stubs.deleteConversation = { _ in throw TestFailure("busy") }
    }

    let result = try await useCase("c-1", forEveryone: true)

    #expect(result == .error(errorType: "TestFailure"))
  }

  @Test("should delete nothing, here or there, when the organisation cannot be reached")
  func whistleUnreachable() async throws {
    givenConversation(.whistle, .active)

    // not stubbed: the request fails
    let result = try await useCase("c-1", forEveryone: true)

    #expect(result == .unreachable)
    #expect(deletes.isEmpty)
    #expect(leftoversCleared.isEmpty)
  }

  @Test("should delete a closed whistle on this phone only, with no request to the organisation")
  func closedWhistle() async throws {
    givenConversation(.whistle, .closed)

    let result = try await useCase("c-1", forEveryone: true)

    #expect(result == .success)
    #expect(whistleRepository.calls.isEmpty)
    #expect(deletes == [.deleteConversation("c-1")])
  }
}
