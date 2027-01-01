import Foundation
import NyxDesignSystem
import NyxDomain
import NyxL10n
import NyxLogicTestSupport
import NyxTestSupport
import Testing

@testable import FeatureChat

/// The forward picker: nyx-android's `ForwardPickerViewModelTest`.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ForwardPickerViewModelTests {
  private let messages = FakeMessageRepository()
  private let viewModel: ForwardPickerViewModel
  private let forwarded = FakeForwardAttachmentRepository()
  private let access = FakeNotificationAccessRepository()
  private let rig = SelectionTestRig()

  init() {
    access.requestNeeded = false
    viewModel = ForwardPickerViewModel(
      getConversations: GetConversationsUseCase(messageRepository: messages),
      openNoteToSelf: OpenNoteToSelfUseCase(messageRepository: messages),
      forward: ForwardMessagesUseCase(
        messageRepository: messages, groupRepository: FakeGroupRepository(),
        sendMessage: SendMessageUseCase(messageRepository: messages),
        forwardAttachments: forwarded,
        transfers: FakeAttachmentTransferRepository(),
        requestNotificationPermission: RequestNotificationPermissionUseCase(
          accessRepository: access,
          pushAllowed: { true },
          prompter: RecordingNotificationPermissionPrompter())),
      selection: rig.selection(),
      observeChatSetup: ObserveChatSetupUseCase(directory: rig.chatSetups))
  }

  private nonisolated static func chat(
    _ id: String, _ name: String, _ type: ConversationType = .group,
    _ status: ConversationStatus = .active, updatedAt: Int64 = 0
  ) -> Conversation {
    Conversation(
      id: id, name: name,
      participants: [
        Participant(
          userId: "did:me", displayName: "Me", avatarUrl: nil, role: .member, joinedAt: 0,
          isCurrentUser: true)
      ], lastMessage: nil, unreadCount: 0, isPinned: false, createdAt: 0,
      updatedAt: updatedAt, type: type, status: status, avatarUrl: nil)
  }

  private func load(_ chats: [Conversation]) async {
    messages.stub { $0.getConversations = { TestStreams.of(chats) } }
    await viewModel.follow()
  }

  @Test("lists only the chats that take a forward, most recent first")
  func lists() async {
    await load([
      Self.chat("old", "Old", updatedAt: 1), Self.chat("new", "New", updatedAt: 9),
      Self.chat("whistle", "W", .whistle, updatedAt: 5),
      Self.chat("closed", "C", .group, .closed, updatedAt: 6),
    ])
    #expect(viewModel.state.candidates.map(\.id) == ["new", "old"])
  }

  @Test("a chat this linked device cannot write in yet is no target")
  func notSetUp() async {
    rig.chatSetups.set(["new"])
    await load([Self.chat("old", "Old", updatedAt: 1), Self.chat("new", "New", updatedAt: 9)])
    #expect(viewModel.state.candidates.map(\.id) == ["old"])
  }

  @Test("splits the four most recent from the rest by name, and a search runs over all of them")
  func sections() async {
    await load(
      (0..<6).map {
        Self.chat(
          "c\($0)", ["Echo", "Delta", "Charlie", "Bravo", "Zulu", "Alpha"][$0],
          updatedAt: Int64(10 - $0))
      })

    let browse = viewModel.state.sections
    #expect(browse.recent.map(\.displayName) == ["Echo", "Delta", "Charlie", "Bravo"])
    #expect(browse.others.map(\.displayName) == ["Alpha", "Zulu"])

    viewModel.onQueryChange(" AL ")
    let found = viewModel.state.sections
    #expect(found.searching && found.recent.isEmpty)
    #expect(found.others.map(\.displayName) == ["Alpha"])
  }

  @Test("picks and unpicks a chat, up to the most a forward goes to, and drops one that went")
  func picks() async {
    await load((0..<12).map { Self.chat("c\($0)", "Chat \($0)") })
    for index in 0..<12 { viewModel.toggle("c\(index)") }

    #expect(viewModel.state.selectedIds.count == ForwardRules.maxTargets)
    #expect(viewModel.state.atLimit)
    viewModel.toggle("c0")
    #expect(!viewModel.state.selectedIds.contains("c0"))

    await load([Self.chat("c1", "Chat 1")])
    #expect(viewModel.state.selectedIds == ["c1"])
  }

  @Test("lists the note to self first, as a stand-in before it exists, and matches it by title")
  func listsTheNote() async {
    await load([Self.chat("a", "Family")])
    viewModel.onNoteTitleChange("Note to self")

    #expect(viewModel.state.sections.note?.id == Conversation.noteToSelfStandInId)
    viewModel.onQueryChange("note")
    #expect(viewModel.state.sections.note != nil)
    viewModel.onQueryChange("family")
    #expect(viewModel.state.sections.note == nil)
  }

  @Test("creates the note when its stand-in is picked")
  func createsTheNote() async {
    await load([Self.chat("source", "Source", .direct)])
    messages.stub { stubs in
      stubs.getOrCreateNoteToSelf = { .noteToSelf(id: "note-1") }
      stubs.getConversationById = { id in
        id == "source" ? Self.chat("source", "Source", .direct) : .noteToSelf(id: id)
      }
      stubs.getMessage = { _ in
        Message(
          id: "m", conversationId: "source", senderId: "did:me", content: "hi", timestamp: 1,
          status: .sent, type: .text)
      }
    }
    var reported: [Int] = []
    viewModel.toggle(Conversation.noteToSelfStandInId)
    viewModel.send(from: "source", messageIds: ["m"], onSent: { reported.append($0) })
    #expect(await waitUntil { !reported.isEmpty })
    #expect(reported == [1])
  }

  @Test("sends to a hidden note only after the right secret code")
  func hiddenNoteAsksTheCode() async {
    await load([Self.chat("source", "Source", .direct)])
    var hidden = Conversation.noteToSelf(id: "note-1")
    hidden.isHidden = true
    let note = hidden
    messages.stub { stubs in
      stubs.getOrCreateNoteToSelf = { note }
      stubs.getConversationById = { id in
        id == "source" ? Self.chat("source", "Source", .direct) : note
      }
      stubs.getMessage = { _ in
        Message(
          id: "m", conversationId: "source", senderId: "did:me", content: "hi", timestamp: 1,
          status: .sent, type: .text)
      }
    }
    rig.isHiddenCodeSet.stub(true)
    let selection = viewModel.selection
    var reported: [Int] = []
    viewModel.toggle(Conversation.noteToSelfStandInId)
    viewModel.send(from: "source", messageIds: ["m"], onSent: { reported.append($0) })
    #expect(await waitUntil { selection.state.awaitingCode })
    #expect(reported.isEmpty)
    #expect(viewModel.state.error == nil)

    // A wrong code closes the sheet and sends nothing
    selection.onCode(SelectionTestRig.wrongCode)
    #expect(await waitUntil { !selection.state.awaitingCode })
    #expect(reported.isEmpty)

    viewModel.send(from: "source", messageIds: ["m"], onSent: { reported.append($0) })
    #expect(await waitUntil { selection.state.awaitingCode })
    selection.onCode(SelectionTestRig.code)
    #expect(await waitUntil { !reported.isEmpty })
    #expect(reported == [1])
  }

  @Test("starts each opening from nothing picked")
  func resets() async {
    await load([Self.chat("a", "A")])
    viewModel.toggle("a")
    viewModel.onQueryChange("q")
    viewModel.onCommentChange("note")

    viewModel.reset()

    #expect(viewModel.state.selectedIds.isEmpty && viewModel.state.query.isEmpty)
    #expect(viewModel.state.comment.isEmpty && !viewModel.state.sending)
  }

  @Test("sends nothing with no chat picked, and reports how many chats it goes to")
  func sends() async {
    await load([
      Self.chat("source", "Source", .direct), Self.chat("a", "A"), Self.chat("b", "B"),
    ])
    messages.stub { stubs in
      stubs.getConversationById = { id in
        id == "source" ? Self.chat("source", "Source", .direct) : Self.chat(id, id)
      }
      stubs.getMessage = { _ in
        Message(
          id: "m", conversationId: "source", senderId: "did:me", content: "hi", timestamp: 1,
          status: .sent, type: .text)
      }
    }
    var reported: [Int] = []
    viewModel.send(from: "source", messageIds: ["m"], onSent: { reported.append($0) })
    #expect(reported.isEmpty && !viewModel.state.sending)

    viewModel.toggle("a")
    viewModel.toggle("b")
    viewModel.send(from: "source", messageIds: ["m"], onSent: { reported.append($0) })

    #expect(await waitUntil { !reported.isEmpty })
    #expect(reported == [2])
  }

  @Test("stays open and says why when the forward is refused")
  func refused() async {
    await load([Self.chat("a", "A")])
    viewModel.toggle("a")
    var reported = false

    viewModel.send(from: "missing-source", messageIds: ["m"], onSent: { _ in reported = true })

    #expect(await waitUntil { viewModel.state.error != nil })
    #expect(viewModel.state.error == .forwardRefused)
    #expect(!reported && !viewModel.state.sending)
    viewModel.toggle("a")
    #expect(viewModel.state.error == nil)
  }

  @Test("says to download an item that is not on the phone")
  func refusedWithoutTheItem() async {
    await load([Self.chat("source", "Source", .direct)])
    messages.stub { stubs in
      stubs.getConversationById = { _ in Self.chat("source", "Source", .direct) }
      stubs.getMessage = { _ in
        Message(
          id: "photo", conversationId: "source", senderId: "did:me", content: "", timestamp: 1,
          status: .sent, type: .image)
      }
    }
    forwarded.stub { $0.isForwardable = { _ in false } }
    viewModel.toggle("source")

    viewModel.send(from: "source", messageIds: ["photo"], onSent: { _ in })

    #expect(await waitUntil { viewModel.state.error != nil })
    #expect(viewModel.state.error == .forwardRefusedNotHere)
  }

  @Test("keeps the picked ids, the query and the comment out of its text")
  func textForm() async {
    await load([Self.chat("secret-chat", "Secret")])
    viewModel.toggle("secret-chat")
    viewModel.onQueryChange("secret-query")
    viewModel.onCommentChange("secret-comment")

    #expect(!viewModel.state.description.contains("secret"))
  }
}
