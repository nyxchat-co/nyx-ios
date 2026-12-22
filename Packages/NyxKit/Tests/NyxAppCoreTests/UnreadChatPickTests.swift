import NyxDomain
import NyxTestSupport
import Testing

@testable import NyxAppCore

/// nyx-android's `UnreadChatPickTest`, and the wait of `FindUnreadChatUseCase`.
struct UnreadChatPickTests {
  private static let now: Int64 = 1_000

  private static func chat(
    _ id: String, unread: Int = 0, hidden: Bool = false, mutedUntil: Int64? = nil,
    type: ConversationType = .direct, status: ConversationStatus = .active
  ) -> Conversation {
    Conversation(
      id: id, name: nil, participants: [], lastMessage: nil, unreadCount: unread, isPinned: false,
      mutedUntil: mutedUntil, createdAt: 0, updatedAt: 0, type: type, status: status,
      avatarUrl: nil, isHidden: hidden)
  }

  @Test(
    "should pick the one visible unmuted live chat with an unread message, and nothing otherwise",
    arguments: [
      ("none unread", [chat("a"), chat("b")], UnreadChatPick.none),
      ("one unread", [chat("a"), chat("b", unread: 2)], .one("b")),
      ("several unread", [chat("a", unread: 1), chat("b", unread: 1)], .several),
      ("a group counts", [chat("g", unread: 1, type: .group)], .one("g")),
      ("hidden", [chat("h", unread: 1, hidden: true)], .none),
      ("muted", [chat("m", unread: 1, mutedUntil: now + 1)], .none),
      ("mute over", [chat("m", unread: 1, mutedUntil: now)], .one("m")),
      ("whistle", [chat("w", unread: 1, type: .whistle)], .none),
      ("closed", [chat("c", unread: 1, status: .closed)], .none),
      (
        "the others do not hide the one",
        [
          chat("h", unread: 1, hidden: true), chat("m", unread: 1, mutedUntil: now + 1),
          chat("x", unread: 1),
        ],
        .one("x")
      ),
    ])
  func pick(_ name: String, rows: [Conversation], expected: UnreadChatPick) {
    #expect(UnreadChatPick.of(rows, now: Self.now) == expected, "\(name)")
  }

  @Test("should wait for the message to arrive, and give up when none does")
  func waits() async {
    let repository = FakeMessageRepository()
    repository.stub {
      $0.getConversations = {
        TestStreams.of([Self.chat("a")], [Self.chat("a", unread: 1)])
      }
    }
    let found = FindUnreadChatUseCase(messages: repository, wait: .seconds(5))
    #expect(await found() == "a")

    let empty = FakeMessageRepository()
    empty.stub { $0.getConversations = { TestStreams.of([Self.chat("a")]) } }
    #expect(await FindUnreadChatUseCase(messages: empty, wait: .milliseconds(50))() == nil)
  }
}
