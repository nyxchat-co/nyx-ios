import Foundation
import NyxCallProtocol
import NyxDesignSystem
import NyxDomain
import NyxL10n
import Testing

/// The last call as a direct chat's row: it shows over an older message and sorts the chat up. The
/// row going back to the message once the call is gone is read from the stream, in the data tests.
struct ChatRowCallTests {
  private static func chat(_ id: String, messageAt: Int64) -> Conversation {
    Conversation(
      id: id, name: nil,
      participants: [
        Participant(
          userId: "me", displayName: "Me", avatarUrl: nil, role: .member, joinedAt: 0,
          isCurrentUser: true),
        Participant(
          userId: "peer-\(id)", displayName: "Ana", avatarUrl: nil, role: .member, joinedAt: 0,
          isCurrentUser: false),
      ],
      lastMessage: Message(
        id: "m-\(id)", conversationId: id, senderId: "peer-\(id)", content: "See you",
        timestamp: messageAt, status: .delivered, type: .text),
      unreadCount: 2, isPinned: false, createdAt: 0, updatedAt: messageAt, type: .direct,
      status: .active, avatarUrl: nil)
  }

  private static func call(
    _ media: Set<CallMedia> = [.audio], _ outcome: CallOutcome = .answered,
    _ direction: CallDirection = .incoming, at: Int64
  ) -> CallLogEntry {
    CallLogEntry(
      callID: "call-\(at)", conversationID: "1", direction: direction, media: media,
      outcome: outcome, createdAt: at, connectedAt: nil, endedAt: nil)
  }

  private static func row(_ conversation: Conversation) -> ChatItemModel.LastMessage? {
    ChatItemModel(conversation: conversation).lastMessage
  }

  @Test("the newest call shows over an older message, at the call's time, and adds no unread")
  func callOverMessage() {
    let listed = Self.chat("1", messageAt: 1_000).listing(lastCall: Self.call(at: 5_000))
    let row = Self.row(listed)

    #expect(row?.text == L10n.string(.callLogVoice))
    #expect(row?.icon == .phoneIncoming)
    #expect(row?.timestamp == Date(timeIntervalSince1970: 5))
    #expect(ChatItemModel(conversation: listed).unreadCount == 2)
  }

  @Test("a newer message shows over an older call")
  func messageOverCall() {
    let listed = Self.chat("1", messageAt: 9_000).listing(lastCall: Self.call(at: 5_000))

    #expect(Self.row(listed)?.text == "See you")
    #expect(Self.row(listed)?.icon == nil)
  }

  @Test("a missed video call reads as missed with the video icon")
  func missedVideo() {
    let listed = Self.chat("1", messageAt: 1_000)
      .listing(lastCall: Self.call([.audio, .video], .missed, at: 5_000))

    #expect(Self.row(listed)?.text == L10n.string(.callLogMissed))
    #expect(Self.row(listed)?.icon == .video)
  }

  @Test(
    "an incoming call that failed or was cancelled reads as missed",
    arguments: [CallOutcome.failed, .cancelled])
  func unansweredIncoming(outcome: CallOutcome) {
    let listed = Self.chat("1", messageAt: 1_000)
      .listing(lastCall: Self.call([.audio], outcome, at: 5_000))

    #expect(Self.row(listed)?.text == L10n.string(.callLogMissed))
  }

  @Test("an outgoing video call reads as a video call")
  func outgoingVideo() {
    let listed = Self.chat("1", messageAt: 1_000)
      .listing(lastCall: Self.call([.audio, .video], .answered, .outgoing, at: 5_000))

    #expect(Self.row(listed)?.text == L10n.string(.callLogVideo))
  }

  @Test("a call moves its chat above one with a newer message")
  func order() {
    let calling = Self.chat("1", messageAt: 1_000).listing(lastCall: Self.call(at: 5_000))
    let other = Self.chat("2", messageAt: 3_000)

    let listed = FilterConversationsUseCase()(conversations: [other, calling], filter: .all)

    #expect(listed.map(\.id) == ["1", "2"])
  }

  @Test("a group shows no call")
  func group() {
    var chat = Self.chat("1", messageAt: 1_000)
    chat.type = .group

    #expect(chat.listing(lastCall: Self.call(at: 5_000)).lastCall == nil)
  }
}
