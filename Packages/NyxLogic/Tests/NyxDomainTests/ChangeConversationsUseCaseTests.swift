import NyxLogicTestSupport
import Testing

@testable import NyxDomain

/// `ChangeConversationsUseCase` and the two streams of the hidden list: each action is one
/// repository call over every id.
@Suite(.timeLimit(.minutes(1)))
struct ChangeConversationsUseCaseTests {
  private let repository = FakeMessageRepository()
  private var useCase: ChangeConversationsUseCase {
    ChangeConversationsUseCase(messageRepository: repository)
  }

  @Test("should pin, mute, archive, mark read or unread, and hide in one repository call each")
  func oneCallEach() async throws {
    let ids = ["a", "b", "c"]

    try await useCase.pin(ids, pinned: true)
    try await useCase.mute(ids, for: nil)
    try await useCase.archive(ids, archived: true)
    try await useCase.markRead(ids)
    try await useCase.markUnread(ids, unread: true)
    try await useCase.hide(ids, hidden: true)

    #expect(
      repository.calls == [
        .setConversationsPinned(conversationIds: ids, pinned: true),
        .setConversationsMuted(conversationIds: ids, mutedUntil: nil),
        .setConversationsArchived(conversationIds: ids, archived: true),
        .markConversationsRead(conversationIds: ids),
        .setConversationsMarkedUnread(conversationIds: ids, unread: true),
        .setConversationsHidden(conversationIds: ids, hidden: true),
      ])
  }

  @Test("should let a failure of the repository through")
  func failure() async {
    repository.stub { $0.setConversationsHidden = { _, _ in throw TestFailure("disk") } }

    await #expect(throws: TestFailure.self) { try await useCase.hide(["a"], hidden: true) }
  }

  @Test("should read the hidden list and the stream with hidden rows from their own streams")
  func streams() async throws {
    let hidden = Conversation(
      id: "h", name: "h", participants: [], lastMessage: nil, unreadCount: 0, isPinned: false,
      createdAt: 0, updatedAt: 0, type: .direct, status: .active, avatarUrl: nil,
      isHidden: true)
    repository.stub {
      $0.getHiddenConversations = { TestStreams.of([hidden]) }
      $0.getConversationsIncludingHidden = { TestStreams.of([hidden]) }
    }

    var hiddenList: [Conversation] = []
    for try await list in GetHiddenConversationsUseCase(messageRepository: repository)() {
      hiddenList = list
    }
    var everything: [Conversation] = []
    for try await list in GetConversationsIncludingHiddenUseCase(messageRepository: repository)() {
      everything = list
    }

    #expect(hiddenList == [hidden] && everything == [hidden])
    #expect(repository.calls == [.getHiddenConversations, .getConversationsIncludingHidden])
  }
}
