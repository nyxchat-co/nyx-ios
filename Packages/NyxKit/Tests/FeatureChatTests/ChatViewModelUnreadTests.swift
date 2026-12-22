import NyxDomain
import NyxTestSupport
import Testing
import os

@testable import FeatureChat

/// The "new messages" line of a chat: what is unread is read before opening the chat marks it
/// read, a chat with nothing unread has none, and the window reaches back to the first unread
/// message when it is older than the newest page.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ChatViewModelUnreadTests {
  private let fixture = ChatFixture()

  private static func history(_ count: Int, status: MessageStatus = .delivered) -> [Message] {
    (1...count).map {
      Message(
        id: "m\($0)", conversationId: ChatFixture.conversationId, senderId: ChatFixture.otherDid,
        content: "Message \($0)", timestamp: Int64($0) * 1_000, status: status, type: .text)
    }
  }

  @Test("the first unread message and the count are read before the chat marks them read")
  func anchorIsReadBeforeTheMarkWrite() async {
    let markedWhenLookedUp = OSAllocatedUnfairLock<Int?>(initialState: nil)
    fixture.stubConversation(ChatFixture.didConversation())
    fixture.stubMessages(Self.history(3))
    fixture.messageRepository.stub { [markCalls = fixture.markMessagesAsRead] in
      $0.getUnreadAnchor = { _, _ in
        markedWhenLookedUp.withLock { $0 = markCalls.calls.count }
        return UnreadAnchor(firstMessageId: "m1", count: 3)
      }
    }

    let viewModel = await fixture.loadedViewModel()

    #expect(viewModel.state.unreadAnchor == UnreadAnchor(firstMessageId: "m1", count: 3))
    #expect(markedWhenLookedUp.withLock { $0 } == 0)
    #expect(fixture.markMessagesAsRead.calls.count == 1)
  }

  @Test("a chat with nothing unread has no line and looks nothing up")
  func nothingUnread() async {
    fixture.stubConversation(ChatFixture.didConversation())
    fixture.stubMessages(Self.history(3, status: .read))

    let viewModel = await fixture.loadedViewModel()

    #expect(viewModel.state.unreadAnchor == nil)
    #expect(
      !fixture.messageRepository.calls.contains {
        if case .getUnreadAnchor = $0 { true } else { false }
      })
  }

  @Test("a first unread message older than the newest page grows the window to hold it")
  func windowReachesTheFirstUnread() async {
    let all = Self.history(500)
    fixture.stubConversation(ChatFixture.didConversation())
    fixture.stubHistory(all)
    fixture.messageRepository.stub {
      $0.getUnreadAnchor = { _, _ in UnreadAnchor(firstMessageId: "m10", count: 491) }
      $0.positionOf = { _, _ in 490 }
    }

    let viewModel = await fixture.loadedViewModel()

    // 490 newer, plus the message and 30 of context, rounded up to pages of 200
    #expect(fixture.windowLimits == [200, 600])
    #expect(viewModel.state.messages.contains { $0.id == "m10" })
    #expect(viewModel.state.scrollToMessageId == nil)
  }

  @Test("a first unread message past 600 rows is not held: no line and the window stays")
  func tooFarBackIsNotHeld() async {
    fixture.stubConversation(ChatFixture.didConversation())
    fixture.stubHistory(Self.history(900))
    fixture.messageRepository.stub {
      $0.getUnreadAnchor = { _, _ in UnreadAnchor(firstMessageId: "m10", count: 891) }
      $0.positionOf = { _, _ in 890 }
    }

    let viewModel = await fixture.loadedViewModel()

    #expect(fixture.windowLimits == [200])
    #expect(viewModel.state.unreadAnchor == nil)
  }
}
