import Foundation
import NyxFoundation
import NyxLogicTestSupport
import NyxProtocol
import Testing
import os

@testable import NyxDomain

/// `ForwardMessagesUseCase`: nyx-android's `ForwardMessagesUseCaseTest`. The sending runs on
/// tasks of its own, so each test waits for what it expects to have been handed over.
@Suite(.timeLimit(.minutes(1)))
struct ForwardMessagesUseCaseTests {
  private static let source = "chat-source"
  private static let direct = "chat-direct"
  private static let group = "chat-group"
  private static let note = "chat-note"
  private static let sourceDid = "did:peer:2.Ez6LSsourceus"
  private static let directDid = "did:peer:2.Ez6LSdirectus"
  private static let groupDid = "did:peer:2.Ez6LSgroupus"

  private let messageRepository = FakeMessageRepository()
  private let groups = FakeGroupRepository()
  private let forwarded = FakeForwardAttachmentRepository()
  private let transfers = FakeAttachmentTransferRepository()
  private let access = FakeNotificationAccessRepository()
  private let told = OSAllocatedUnfairLock(initialState: [[String]]())
  private let useCase: ForwardMessagesUseCase

  init() {
    access.requestNeeded = false
    useCase = ForwardMessagesUseCase(
      messageRepository: messageRepository, groupRepository: groups,
      sendMessage: SendMessageUseCase(messageRepository: messageRepository),
      forwardAttachments: forwarded, transfers: transfers,
      requestNotificationPermission: RequestNotificationPermissionUseCase(
        accessRepository: access,
        pushAllowed: { true },
        prompter: RecordingNotificationPermissionPrompter()),
      spread: { [told] ids in told.withLock { $0.append(ids) } })
    groups.stub { $0.getOurGroupDid = { $0 == Self.group ? Self.groupDid : nil } }
    given(
      chats: [
        chat(Self.source, .direct, did: Self.sourceDid),
        chat(Self.direct, .direct, did: Self.directDid),
        chat(Self.group, .group), chat(Self.note, .noteToSelf, did: Self.sourceDid),
      ],
      messages: [
        text("m1", "first", at: 1), text("m2", "second", at: 2),
        text("m3", "hi @Bob", at: 4, mentions: [Mention(start: 3, len: 4, did: "did:key:zB")]),
        Message(
          id: "photo", conversationId: Self.source, senderId: Self.sourceDid, content: "a caption",
          timestamp: 3, status: .sent, type: .image),
      ])
  }

  @Test("sends each text to each chat under that chat's DID in the order sent, then the comment")
  func sendsTextsThenComment() async throws {
    let result = try await useCase(
      params(["m2", "m1"], to: [Self.direct, Self.group], comment: "  look at these \u{0}"))

    #expect(result == ForwardResult(targets: 2, refusedTargets: 0))
    #expect(await waitUntil { sent().count == 6 })
    #expect(
      sent().filter { $0.conversationId == Self.direct }.map { [$0.content, $0.senderId] }
        == [
          ["first", Self.directDid], ["second", Self.directDid], ["look at these", Self.directDid],
        ])
    #expect(
      sent().filter { $0.conversationId == Self.group }.map(\.senderId)
        == Array(repeating: Self.groupDid, count: 3))
    #expect(sent().allSatisfy { $0.replyTo == nil && $0.linkPreview == nil })
  }

  @Test("tells of every chat of a forward before it writes any")
  func spreadsTheTargets() async throws {
    try await useCase(params(["m1"], to: [Self.direct, Self.group]))

    #expect(told.withLock { $0 } == [[Self.direct, Self.group]])
  }

  @Test("sends the text of a message that mentions someone without its mentions")
  func leavesMentionsBehind() async throws {
    try await useCase(params(["m3"], to: [Self.group]))

    #expect(await waitUntil { sent().count == 1 })
    #expect(sent().map(\.content) == ["hi @Bob"])
    #expect(sent().allSatisfy { $0.mentions.isEmpty })
  }

  @Test("sends no comment when it is blank")
  func blankComment() async throws {
    try await useCase(params(["m1"], to: [Self.direct], comment: " \n "))

    #expect(await waitUntil { sent().count == 1 })
    #expect(sent().map(\.content) == ["first"])
  }

  @Test("makes an attachment message again, announcing it, except into the note to self")
  func attachmentMadeAgain() async throws {
    try await useCase(params(["photo"], to: [Self.direct, Self.note]))

    #expect(await waitUntil { transfers.calls.count == 2 })
    let made = forwarded.calls.compactMap { call -> Message? in
      if case .createForward(let message, "photo") = call { message } else { nil }
    }
    #expect(Set(made.map(\.conversationId)) == [Self.direct, Self.note])
    #expect(Set(made.map(\.id)).count == 2 && !made.contains { $0.id == "photo" })
    #expect(made.allSatisfy { $0.status == .sending && $0.content == "a caption" })
    #expect(made.first { $0.conversationId == Self.direct }?.senderId == Self.directDid)
  }

  @Test(
    "hands the attachments of a forward to several chats to the turns, and of one chat not",
    arguments: [1, 2])
  func severalTakeTurns(chats: Int) async throws {
    let seen = OSAllocatedUnfairLock(initialState: [Bool]())
    transfers.stub { $0.enqueueSend = { _ in seen.withLock { $0.append(SendsInTurn.active) } } }

    try await useCase(params(["photo"], to: Array([Self.direct, Self.note].prefix(chats))))

    #expect(await waitUntil { seen.withLock { $0.count } == chats })
    #expect(seen.withLock { $0 } == Array(repeating: chats > 1, count: chats))
  }

  @Test("goes on with the other messages when one fails, and past an attachment that is gone")
  func goesOn() async throws {
    messageRepository.stub { stubs in
      let base = stubs.sendMessage
      stubs.sendMessage = { message in
        if message.content == "first" { throw TestFailure("no") }
        return try await base(message)
      }
    }
    forwarded.stub { $0.createForward = { _, _ in nil } }

    try await useCase(params(["m1", "photo", "m2"], to: [Self.direct]))

    #expect(
      await waitUntil {
        forwarded.calls.contains { if case .createForward = $0 { true } else { false } }
      })
    #expect(await waitUntil { sent().map(\.content).contains("second") })
    #expect(transfers.calls.isEmpty)
  }

  @Test("counts a chat or message named twice once, and leaves out the chats that take no forward")
  func countsAndLeavesOut() async throws {
    given(
      chats: [
        chat(Self.source, .direct, did: Self.sourceDid),
        chat(Self.direct, .direct, did: Self.directDid),
        chat("whistle", .whistle, did: Self.sourceDid),
        chat("closed", .direct, did: Self.sourceDid, status: .closed),
      ],
      messages: [text("m1", "first", at: 1)])

    let result = try await useCase(
      params(["m1", "m1"], to: [Self.direct, Self.direct, "whistle", "closed", "missing"]))

    #expect(result == ForwardResult(targets: 1, refusedTargets: 3))
    #expect(await waitUntil { sent().count == 1 })
    #expect(sent().count == 1)
  }

  @Test(
    "refuses, sending nothing, with the field that says what was refused",
    arguments: [
      Refusal("a view-once message", ["vo"], [direct], ForwardMessagesUseCase.fieldMessages),
      Refusal("a deleted message", ["gone"], [direct], ForwardMessagesUseCase.fieldMessages),
      Refusal("a system line", ["sys"], [direct], ForwardMessagesUseCase.fieldMessages),
      Refusal("a blank text", ["blank"], [direct], ForwardMessagesUseCase.fieldMessages),
      Refusal(
        "a message of another chat", ["other"], [direct], ForwardMessagesUseCase.fieldMessages),
      Refusal(
        "a message that is not there", ["nope"], [direct], ForwardMessagesUseCase.fieldMessages),
      Refusal("no message", [], [direct], ForwardMessagesUseCase.fieldMessages),
      Refusal(
        "more than 30 messages", (0...30).map { "m\($0)" }, [direct],
        ForwardMessagesUseCase.fieldMessages),
      Refusal("no chat", ["m1"], [], ForwardMessagesUseCase.fieldTargets),
      Refusal(
        "more than 10 chats", ["m1"], (0...10).map { "c\($0)" }, ForwardMessagesUseCase.fieldTargets
      ),
      Refusal("no chat that takes one", ["m1"], ["missing"], ForwardMessagesUseCase.fieldTargets),
      Refusal(
        "a comment over the budget", ["m1"], [direct], ForwardMessagesUseCase.fieldComment,
        comment: String(repeating: "x", count: MessageText.maxChatTextBytes + 1)),
    ])
  func refusals(_ refusal: Refusal) async {
    given(
      chats: [
        chat(Self.source, .direct, did: Self.sourceDid),
        chat(Self.direct, .direct, did: Self.directDid),
        chat("other-chat", .direct, did: Self.sourceDid),
      ],
      messages: [
        text("m1", "first", at: 1), text("vo", "once", at: 2, viewOnce: true),
        text("gone", "bye", at: 3, deletedAt: 9),
        Message(
          id: "sys", conversationId: Self.source, senderId: "", content: "joined", timestamp: 4,
          status: .sent, type: .system),
        text("blank", "  ", at: 5),
        Message(
          id: "other", conversationId: "other-chat", senderId: Self.sourceDid, content: "x",
          timestamp: 6, status: .sent, type: .text),
      ])

    #expect(await field(of: refusal) == refusal.field, "\(refusal.name)")
    #expect(sent().isEmpty && forwarded.calls.isEmpty, "\(refusal.name)")
  }

  @Test("refuses to forward out of a whistle thread and an attachment message not on this device")
  func sourceAndItems() async {
    given(
      chats: [
        chat(Self.source, .whistle, did: Self.sourceDid),
        chat(Self.direct, .direct, did: Self.directDid),
      ],
      messages: [text("m1", "first", at: 1)])
    #expect(
      await field(of: Refusal("whistle", ["m1"], [Self.direct], ""))
        == ForwardMessagesUseCase.fieldSource)

    given(
      chats: [
        chat(Self.source, .direct, did: Self.sourceDid),
        chat(Self.direct, .direct, did: Self.directDid),
      ],
      messages: [
        Message(
          id: "photo", conversationId: Self.source, senderId: Self.sourceDid, content: "",
          timestamp: 3, status: .sent, type: .image)
      ])
    forwarded.stub { $0.isForwardable = { _ in false } }
    #expect(
      await field(of: Refusal("not on device", ["photo"], [Self.direct], ""))
        == ForwardMessagesUseCase.fieldItems)
  }

  @Test("keeps the ids and the comment out of its text form")
  func textForm() {
    let text = ForwardParams(
      sourceConversationId: "secret-chat", messageIds: ["secret-id"],
      targetConversationIds: ["secret-target"], comment: "secret words"
    ).description

    #expect(text == "ForwardParams(messages=1, targets=1)")
  }

  // MARK: Fixtures

  struct Refusal: Sendable, CustomTestStringConvertible {
    let name: String
    let ids: [String]
    let targets: [String]
    let field: String
    var comment: String?

    init(
      _ name: String, _ ids: [String], _ targets: [String], _ field: String, comment: String? = nil
    ) {
      self.name = name
      self.ids = ids
      self.targets = targets
      self.field = field
      self.comment = comment
    }

    var testDescription: String { name }
  }

  private func field(of refusal: Refusal) async -> String? {
    do {
      try await useCase(
        ForwardParams(
          sourceConversationId: Self.source, messageIds: refusal.ids,
          targetConversationIds: refusal.targets, comment: refusal.comment))
      return nil
    } catch AppError.validationError(_, _, let field, _) {
      return field
    } catch {
      return nil
    }
  }

  private func params(_ ids: [String], to targets: [String], comment: String? = nil)
    -> ForwardParams
  {
    ForwardParams(
      sourceConversationId: Self.source, messageIds: ids, targetConversationIds: targets,
      comment: comment)
  }

  private func sent() -> [Message] {
    messageRepository.calls.compactMap { call in
      if case .sendMessage(let message) = call { message } else { nil }
    }
  }

  private func text(
    _ id: String, _ content: String, at timestamp: Int64, viewOnce: Bool = false,
    deletedAt: Int64? = nil, mentions: [Mention] = []
  ) -> Message {
    Message(
      id: id, conversationId: Self.source, senderId: Self.sourceDid, content: content,
      timestamp: timestamp, status: .sent, type: .text, mentions: mentions, deletedAt: deletedAt,
      viewOnce: viewOnce)
  }

  private func chat(
    _ id: String, _ type: ConversationType, did: String? = nil, status: ConversationStatus = .active
  ) -> Conversation {
    Conversation(
      id: id, name: nil,
      participants: did.map {
        [
          Participant(
            userId: $0, displayName: "Me", avatarUrl: nil, role: .member, joinedAt: 0,
            isCurrentUser: true)
        ]
      } ?? [],
      lastMessage: nil, unreadCount: 0, isPinned: false, createdAt: 0,
      updatedAt: 0, type: type, status: status, avatarUrl: nil)
  }

  private func given(chats: [Conversation], messages: [Message]) {
    messageRepository.stub { stubs in
      stubs.getConversationById = { id in chats.first { $0.id == id } }
      stubs.getMessage = { id in messages.first { $0.id == id } }
    }
  }
}
