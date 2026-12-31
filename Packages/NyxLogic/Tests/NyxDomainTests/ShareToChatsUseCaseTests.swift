import Foundation
import NyxFoundation
import NyxLogicTestSupport
import Testing
import os

@testable import NyxDomain

/// `ShareToChatsUseCase`: one share sent to several chats. The text sends run on tasks of their
/// own, so a test waits for what it expects to have been handed over.
@Suite(.timeLimit(.minutes(1)))
struct ShareToChatsUseCaseTests {
  private static let direct = "chat-direct"
  private static let note = "chat-note"
  private static let whistle = "chat-whistle"
  private static let closed = "chat-closed"
  private static let ourDid = "did:peer:2.Ez6LSour"
  private static let textShare = SharedContent(text: "shared")
  private static let fileShare = SharedContent(documents: ["nyx-pick://report"], text: "shared")

  private let messageRepository = FakeMessageRepository()
  private let outgoing = FakeOutgoingAttachmentRepository()
  private let transfers = FakeAttachmentTransferRepository()
  private let pendingShare = PendingShareStore()
  private let useCase: ShareToChatsUseCase
  /// The chats each share was told of, with whether anything of it was stored by then.
  private let told = OSAllocatedUnfairLock(initialState: [([String], Bool)]())

  init() {
    let access = FakeNotificationAccessRepository()
    access.requestNeeded = false
    useCase = ShareToChatsUseCase(
      messageRepository: messageRepository, groupRepository: FakeGroupRepository(),
      classifyPicked: ClassifyPickedAttachmentsUseCase(pickedSources: FakePickedSourceRepository()),
      sendAttachments: SendAttachmentsUseCase(
        messageRepository: messageRepository, outgoingAttachments: outgoing,
        whistleAttachments: FakeWhistleAttachmentsRepository(), transfers: transfers,
        requestNotificationPermission: RequestNotificationPermissionUseCase(
          accessRepository: access, pushAllowed: { true },
          prompter: RecordingNotificationPermissionPrompter())),
      pendingShare: pendingShare,
      spread: { [told, messageRepository, outgoing] ids in
        let texts = messageRepository.calls.contains { call in
          if case .storeForSending = call { true } else { false }
        }
        let items = outgoing.calls.contains { call in
          if case .createMessages = call { true } else { false }
        }
        told.withLock { $0.append((ids, texts || items)) }
      })
    let chats = [
      Self.chat(Self.direct, .direct), Self.chat(Self.note, .noteToSelf),
      Self.chat(Self.whistle, .whistle), Self.chat(Self.closed, .direct, status: .closed),
    ]
    messageRepository.stub { stubs in
      stubs.getConversationById = { id in chats.first { $0.id == id } }
    }
  }

  @Test("stores the text of every chat in one step before the first is sent")
  func storesAllTextsBeforeSending() async throws {
    pendingShare.offer(Self.textShare)

    let result = try await useCase(
      params(Self.textShare, "  edited ", to: [Self.direct, Self.whistle, Self.note, Self.closed]))

    #expect(result?.targets == [Self.direct, Self.note])
    #expect(result?.refusedTargets == [Self.whistle, Self.closed])
    #expect(!pendingShare.isAwaitingTarget)
    #expect(await waitUntil { sent().count == 2 })
    let stores = messageRepository.calls.compactMap { call -> [Message]? in
      if case .storeForSending(let messages) = call { messages } else { nil }
    }
    #expect(stores.count == 1)
    let stored = stores.first ?? []
    #expect(stored.map(\.conversationId) == [Self.direct, Self.note])
    #expect(stored.map(\.content) == ["edited", "edited"])
    #expect(stored.map(\.senderId) == [Self.ourDid, Self.ourDid])
    #expect(Set(sent()) == Set(stored.map(\.id)))
  }

  @Test("stores the items of every chat at once, the text as their caption")
  func storesItemsOfEveryChatAtOnce() async throws {
    pendingShare.offer(Self.fileShare)

    _ = try await useCase(params(Self.fileShare, "look", to: [Self.direct, Self.note]))

    let creates = outgoing.calls.compactMap { call -> [Message]? in
      if case .createMessages(let messages, _, _) = call { messages } else { nil }
    }
    #expect(creates.count == 1)
    let created = creates.first ?? []
    #expect(created.map(\.conversationId) == [Self.direct, Self.note])
    #expect(created.map(\.content) == ["look", "look"])
    #expect(transfers.calls == created.map { .enqueueSend(messageId: $0.id) })
  }

  @Test(
    "tells of the chats of a share before any of it is stored, so their mailboxes take turns",
    arguments: [textShare, fileShare])
  func tellsOfTheChatsFirst(content: SharedContent) async throws {
    pendingShare.offer(content)

    _ = try await useCase(params(content, "look", to: [Self.direct, Self.closed, Self.note]))

    let heard = told.withLock { $0 }
    #expect(heard.map(\.0) == [[Self.direct, Self.note]])
    #expect(heard.map(\.1) == [false])
  }

  @Test(
    "hands the attachments of a share to several chats to the turns, and of one chat not",
    arguments: [1, 2])
  func severalTakeTurns(chats: Int) async throws {
    let seen = OSAllocatedUnfairLock(initialState: [Bool]())
    transfers.stub { $0.enqueueSend = { _ in seen.withLock { $0.append(SendsInTurn.active) } } }
    pendingShare.offer(Self.fileShare)

    _ = try await useCase(
      params(Self.fileShare, "", to: Array([Self.direct, Self.note].prefix(chats))))

    #expect(seen.withLock { $0 } == Array(repeating: chats > 1, count: chats))
  }

  @Test("keeps the share waiting when nothing could be stored")
  func keepsShareWhenStoreFails() async throws {
    outgoing.stub { $0.createMessages = { _, _, _ in throw TestFailure("disk full") } }
    pendingShare.offer(Self.fileShare)

    await #expect(throws: TestFailure.self) {
      try await useCase(params(Self.fileShare, "", to: [Self.direct]))
    }

    #expect(pendingShare.isAwaitingTarget)
    #expect(transfers.calls.isEmpty)
  }

  @Test("sends nothing when no picked chat takes it, or when the share no longer waits")
  func sendsNothing() async throws {
    pendingShare.offer(Self.textShare)
    await #expect(throws: AppError.self) {
      try await useCase(params(Self.textShare, "hi", to: [Self.whistle]))
    }
    #expect(pendingShare.isAwaitingTarget)

    pendingShare.cancel()
    let result = try await useCase(params(Self.textShare, "hi", to: [Self.direct]))

    #expect(result == nil)
    #expect(
      !messageRepository.calls.contains { call in
        if case .storeForSending = call { true } else { false }
      })
  }

  private func params(_ content: SharedContent, _ text: String, to ids: [String])
    -> ShareToChatsParams
  {
    ShareToChatsParams(content: content, text: text, targetConversationIds: ids)
  }

  private func sent() -> [String] {
    messageRepository.calls.compactMap { call in
      if case .sendStored(let messageId) = call { messageId } else { nil }
    }
  }

  private static func chat(
    _ id: String, _ type: ConversationType, status: ConversationStatus = .active
  ) -> Conversation {
    Conversation(
      id: id, name: nil,
      participants: [
        Participant(
          userId: ourDid, displayName: "Me", avatarUrl: nil, role: .member, joinedAt: 0,
          isCurrentUser: true)
      ],
      lastMessage: nil, unreadCount: 0, isPinned: false, createdAt: 0,
      updatedAt: 0, type: type, status: status, avatarUrl: nil)
  }
}
