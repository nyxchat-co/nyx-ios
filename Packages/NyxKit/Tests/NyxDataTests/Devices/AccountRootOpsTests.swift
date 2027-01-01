import Foundation
import NyxDomain
import NyxFoundation
import NyxLogicTestSupport
import NyxProtocol
import Testing
import os

@testable import NyxData

/// Whom the main device invites for a linked one: whom its own picker lists, and nobody else.
@Suite(.timeLimit(.minutes(1)))
struct AccountRootOpsTests {
  private static let ana = "did:peer:2.EzAna"

  private let messages = FakeMessageRepository()
  private let groups = FakeGroupRepository()
  private let invites = FakeInviteRepository()
  private let connection = RequireConnectionUseCase(
    webSocketRepository: FakeWebSocketRepository(connected: true), anonymity: AlwaysOn())
  private let told = OSAllocatedUnfairLock(initialState: [[String]]())

  private func ops() throws -> AccountRootOps {
    AccountRootOps(
      invites: invites, users: FakeUserRepository(),
      createGroup: CreateGroupUseCase(groupRepository: groups, requireConnection: connection),
      sendInvite: SendGroupInviteUseCase(groupRepository: groups, requireConnection: connection),
      acceptInvite: AcceptGroupInviteUseCase(
        groupRepository: groups, userRepository: FakeUserRepository(),
        requireConnection: connection),
      messages: messages,
      requestWithCode: RequestWithCodeUseCase(
        wordCode: WordCode(words: Bip39Wordlist.english),
        endpoint: GetMediatorServiceEndpointUseCase(
          mediatorEndpointRepository: FakeMediatorEndpointRepository(endpoint: "https://m.example")),
        generateDid: GeneratePairwiseDidUseCase(naviaRepository: FakeNaviaRepository()),
        mediatorDid: "did:peer:2.EzMediator",
        sendAuth: SendAuthMessageUseCase(inviteRepository: invites),
        take: TakeInviteCodeUseCase(inviteRepository: invites),
        createConversation: CreateConversationUseCase(messageRepository: messages),
        deleteConversation: { _ in },
        sendInvite: SendInviteMessageUseCase(inviteRepository: invites)),
      historyServer: HistoryServer(
        sessions: FakeTransferSessions(), archive: EmptyLinkArchive(),
        directory: DeviceDirectory(store: try TestDatabase().deviceStore)),
      spread: { [told] chats in told.withLock { $0.append(chats) } },
      releaseLists: { _ in [] },
      ourGroupDid: { $0 == "g1" ? "did:mailbox" : nil },
      isOnMailbox: { $0 == "did:mailbox" })
  }

  @Test("a chat stays off the main connection where the DID we speak from in it is a mailbox")
  func staysOffMainOnAMailbox() async throws {
    messages.stub {
      $0.getConversationById = { id in
        guard id != "gone" else { return nil }
        var direct = chat(id: id)
        direct.participants = [
          Participant(
            userId: id == "c1" ? "did:mailbox" : "did:main", displayName: "Me", avatarUrl: nil,
            role: .member, joinedAt: 1, isCurrentUser: true)
        ]
        return direct
      }
    }
    let ops = try ops()

    var off: [Bool] = []
    for id in ["g1", "c1", "c2", "gone"] { off.append(await ops.staysOffMain(conversationId: id)) }
    #expect(off == [true, true, false, false])
  }

  @Test("a chat that is hidden or not active is answered as someone we have no chat with")
  func invitesWhomThePickerLists() async throws {
    groups.stub {
      $0.sendGroupInvite = { _, _, _ in .error(GroupFailure.alreadyMember.appError) }
    }
    let ops = try ops()
    func invite(_ chat: Conversation?) async -> Bool {
      messages.stub { $0.findConversationByParticipantDid = { _ in chat } }
      return await ops.inviteToGroup("g1", members: [Self.ana])
    }

    for chat in [nil, chat(hidden: true), chat(status: .pending), chat(type: .whistle)] {
      #expect(await !invite(chat))
    }
    #expect(groups.calls.isEmpty)

    #expect(await invite(chat()))
    #expect(groups.calls.count == 1)
  }

  @Test("a round a linked device asks for is stored whole and its chats told of")
  func spreadsTheRound() async throws {
    let bob = "did:peer:2.EzBob"
    let (ana, other) = (chat(), chat(id: "c2"))
    messages.stub {
      $0.findConversationByParticipantDid = { did in did == bob ? other : ana }
    }
    groups.stub {
      $0.sendGroupInvite = { _, _, _ in .error(GroupFailure.alreadyMember.appError) }
    }

    #expect(try await ops().inviteToGroup("g1", members: [Self.ana, bob]))

    #expect(groups.queuedRounds == [[Self.ana, bob, "after 0"]])
    #expect(told.withLock { $0 } == [["c1", "c2"]])
  }

  @Test(
    "the main device joins by its own row of the invite a linked one names",
    arguments: [
      (NamedInvite.invite("mine"), "g1", "did:inviter", ["mine"]),
      (.member, "g1", "did:inviter", []),
      (.unknown, "g1", "did:inviter", ["theirs"]),
      (.invite("mine"), "g1", nil, ["theirs"]),
      (.invite("mine"), nil, "did:inviter", ["theirs"]),
    ] as [(NamedInvite, String?, String?, [String])])
  func joinsByTheNamedInvite(
    held: NamedInvite, group: String?, inviter: String?, accepted: [String]
  ) async throws {
    groups.stub {
      $0.incomingInvite = { _, _ in held }
      $0.acceptIncomingInvite = { _, _ in .success("g1") }
    }

    #expect(
      try await ops().acceptGroup(inviteId: "theirs", groupId: group, inviterGroupDid: inviter))

    let asked = groups.calls.compactMap {
      if case .acceptIncomingInvite(let id, _) = $0 { id } else { nil }
    }
    #expect(asked == accepted)
  }

  private func chat(
    id: String = "c1",
    type: ConversationType = .direct, status: ConversationStatus = .active, hidden: Bool = false
  ) -> Conversation {
    var chat = Conversation(
      id: id, name: "Ana", participants: [], lastMessage: nil, unreadCount: 0, isPinned: false,
      createdAt: 1, updatedAt: 1, type: type, status: status, avatarUrl: nil)
    chat.isHidden = hidden
    return chat
  }
}
