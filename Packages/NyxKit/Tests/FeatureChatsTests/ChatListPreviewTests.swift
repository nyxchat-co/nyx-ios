import Foundation
import NyxDesignSystem
import NyxDomain
import NyxL10n
import Testing

/// The chat-list preview of an attachment message (`docs/protocols/attachments.md`, "On the
/// device"): the kind as a word when there is no caption, the caption itself when there is one, and
/// a text message left as it is: nyx-android's `ChatListPreviewTest`, case for case, with the same
/// names.
///
/// And who a group preview credits the message to: us, a participant, a member who left (no longer
/// a participant, still named by their member row), or a short DID tail.
struct ChatListPreviewTests {
  static let aliceDid = "did:key:zAlice"
  static let bobDid = "did:key:zBob"
  static let carolDid = "did:key:zCarolx7Qk2a"

  @Test("an attachment message with no caption previews as its kind")
  func attachmentKind() {
    #expect(ChatListPreview.attachmentPreviewKey(message(.image, "")) == .attachmentPreviewPhoto)
    #expect(ChatListPreview.attachmentPreviewKey(message(.video, "")) == .attachmentPreviewVideo)
    #expect(ChatListPreview.attachmentPreviewKey(message(.audio, "")) == .attachmentPreviewVoice)
    #expect(ChatListPreview.attachmentPreviewKey(message(.file, "")) == .attachmentPreviewFile)
  }

  @Test("a caption previews as itself")
  func caption() {
    #expect(
      ChatListPreview.attachmentPreviewKey(message(.image, "The second page is the one I meant."))
        == nil)
  }

  @Test("a text message is left alone, blank or not")
  func textMessage() {
    #expect(ChatListPreview.attachmentPreviewKey(message(.text, "Hello")) == nil)
    #expect(ChatListPreview.attachmentPreviewKey(message(.text, "")) == nil)
    #expect(ChatListPreview.attachmentPreviewKey(message(.system, "")) == nil)
  }

  @Test("whitespace alone counts as no caption")
  func whitespace() {
    #expect(
      ChatListPreview.attachmentPreviewKey(message(.image, "  \n")) == .attachmentPreviewPhoto)
  }

  @Test("a group message of ours is credited to us")
  func ours() {
    #expect(
      ChatListPreview.groupPreviewSender(
        conversation: group(), senderId: Self.aliceDid, leftMemberNames: [:]) == .you)
  }

  @Test("a participant is credited by name")
  func participantName() {
    #expect(
      ChatListPreview.groupPreviewSender(
        conversation: group(), senderId: Self.bobDid, leftMemberNames: [Self.bobDid: "Old Bob"])
        == .named("Bob"))
  }

  @Test("a member who left is credited by the name their member row keeps")
  func leftMember() {
    #expect(
      ChatListPreview.groupPreviewSender(
        conversation: group(), senderId: Self.carolDid, leftMemberNames: [Self.carolDid: "Carol"])
        == .named("Carol"))
  }

  @Test("a sender with no name anywhere is credited by a DID tail")
  func didTail() {
    #expect(
      ChatListPreview.groupPreviewSender(
        conversation: group(), senderId: Self.carolDid, leftMemberNames: [:])
        == .named("\u{2026}x7Qk2a"))
    #expect(
      ChatListPreview.groupPreviewSender(
        conversation: group(), senderId: Self.carolDid, leftMemberNames: [Self.carolDid: " "])
        == .named("\u{2026}x7Qk2a"))
    #expect(
      ChatListPreview.groupPreviewSender(conversation: group(), senderId: "", leftMemberNames: [:])
        == .unknown)
  }

  // MARK: Added on iOS

  @Test("the ids are compared by their code units, and the tail is cut in them")
  func codeUnits() {
    // "e\u{301}" is canonically "\u{E9}" to Swift, and a different id to Kotlin.
    let decomposed = "did:key:zCaf" + "e\u{301}"
    #expect(
      ChatListPreview.groupPreviewSender(
        conversation: group(), senderId: decomposed, leftMemberNames: ["did:key:zCaf\u{E9}": "Café"]
      )
        == .named("\u{2026}zCafe\u{301}"))
    #expect(ChatListPreview.groupSenderDidTail == 6)
  }

  private func group() -> Conversation {
    Conversation(
      id: "group-1",
      name: "Projekat",
      participants: [
        participant(Self.aliceDid, "Alice", isCurrentUser: true), participant(Self.bobDid, "Bob"),
      ],
      lastMessage: nil,
      unreadCount: 0,
      isPinned: false,
      createdAt: 0,
      updatedAt: 0,
      type: .group,
      status: .active,
      avatarUrl: nil
    )
  }

  private func participant(_ userId: String, _ displayName: String, isCurrentUser: Bool = false)
    -> Participant
  {
    Participant(
      userId: userId,
      displayName: displayName,
      avatarUrl: nil,
      role: .member,
      joinedAt: 0,
      isCurrentUser: isCurrentUser
    )
  }

  private func message(_ type: MessageType, _ content: String) -> Message {
    Message(
      id: "message-1",
      conversationId: "conversation-1",
      senderId: "did:peer:2.Ez6LSpAlice",
      content: content,
      timestamp: 1_000,
      status: .delivered,
      type: type
    )
  }
}

extension ChatListPreviewTests {
  @Test("a newer reaction previews as who reacted, and ours as You, at the reaction's time")
  func reactionPreview() {
    var chat = Conversation(
      id: "c1", name: nil,
      participants: [
        Participant(
          userId: Self.aliceDid, displayName: "Alice", avatarUrl: nil, role: .member, joinedAt: 0,
          isCurrentUser: true),
        Participant(
          userId: Self.bobDid, displayName: "Bob", avatarUrl: nil, role: .member, joinedAt: 0,
          isCurrentUser: false),
      ],
      lastMessage: nil, unreadCount: 3, isPinned: false, createdAt: 0,
      updatedAt: 0, type: .direct, status: .active, avatarUrl: nil)

    chat.lastReaction = ConversationReaction(reactorDid: Self.bobDid, emoji: "👍", at: 5_000)
    let theirs = ChatItemModel(conversation: chat).lastMessage
    chat.lastReaction = ConversationReaction(reactorDid: Self.aliceDid, emoji: "👍", at: 6_000)
    let ours = ChatItemModel(conversation: chat).lastMessage

    #expect(theirs?.text == L10n.string(.chatPreviewReacted, "Bob", "👍"))
    #expect(ours?.text == L10n.string(.chatPreviewYouReacted, "👍"))
    #expect(ours?.timestamp == Date(timeIntervalSince1970: 6))
    #expect(ChatItemModel(conversation: chat).unreadCount == 3)
  }

  @Test("a nickname names a contact in a group's preview and in a reaction, and never us")
  func nicknames() {
    var group = group()
    group.memberNicknames = [Self.bobDid: "Bobby", "did:peer:2.left": "Sis"]
    func sender(_ did: String) -> ChatItemModel.GroupSender {
      ChatListPreview.groupPreviewSender(
        conversation: group, senderId: did, leftMemberNames: ["did:peer:2.left": "Carol"])
    }
    #expect(sender(Self.bobDid) == .named("Bobby"))
    #expect(sender("did:peer:2.left") == .named("Sis"))
    #expect(sender(Self.aliceDid) == .you)

    var direct = group
    direct.type = .direct
    direct.nickname = "Mum"
    direct.lastReaction = ConversationReaction(reactorDid: Self.bobDid, emoji: "👍", at: 5_000)
    #expect(
      ChatItemModel(conversation: direct).lastMessage?.text
        == L10n.string(.chatPreviewReacted, "Mum", "👍"))
  }
}
