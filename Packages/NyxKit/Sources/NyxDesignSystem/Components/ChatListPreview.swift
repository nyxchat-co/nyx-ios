import Foundation
import NyxCallProtocol
import NyxDomain
import NyxFoundation
import NyxL10n

/// The chat-list preview of a message, and who a group's preview credits it to: nyx-android's
/// `ui/chats/ChatListPreview.kt`, which `ChatItem.kt` reads.
///
/// The preview is the message's text, or, for an attachment message with no caption, the kind of
/// its first item as a word ("Photo", "Video", "Voice message", "File")
/// (`docs/protocols/attachments.md`, "On the device"). It is keyed on the message type rather than
/// its items: the conversation list loads the last message row alone, and `messages.type` is the
/// kind of the first item.
///
/// It lives here, beside `ChatItemModel`, rather than in FeatureChats as on Android: the Chats and
/// Whistles tabs both build their rows from a `Conversation`, and a feature module does not see
/// another.
public enum ChatListPreview {
  /// How many code units of a sender's DID a group preview shows when it has no name for them:
  /// `GROUP_SENDER_DID_TAIL`.
  public static let groupSenderDidTail = 6

  /// The key of the word a message previews as, or nil when it previews as its text:
  /// `attachmentPreviewRes`. A message with a caption, and a text, location or system message,
  /// previews as its text, blank or not.
  public static func attachmentPreviewKey(_ message: Message) -> L10nKey? {
    if !KotlinText.isBlank(message.content) { return nil }
    switch message.type {
    case .image: return .attachmentPreviewPhoto
    case .video: return .attachmentPreviewVideo
    case .audio: return .attachmentPreviewVoice
    case .file: return .attachmentPreviewFile
    case .text, .location, .system: return nil
    }
  }

  /// Who to credit a group message to in the list preview: `groupPreviewSender`.
  ///
  /// The user's nickname for the sender wins. Else it reads the conversation's participants, then `leftMemberNames`, the names of the members
  /// who left by group DID: a member who left is no longer a participant, and their old messages
  /// keep their name. Falls back to a short DID tail rather than a placeholder name, so two unnamed
  /// senders still read as different people. The ids are compared by their code units, as Kotlin
  /// compares them.
  public static func groupPreviewSender(
    conversation: Conversation,
    senderId: String,
    leftMemberNames: [String: String]
  ) -> ChatItemModel.GroupSender {
    let participant = conversation.participants.first { KotlinText.equals($0.userId, senderId) }
    if participant?.isCurrentUser == true { return .you }
    let leftName = leftMemberNames.first { KotlinText.equals($0.key, senderId) }?.value
    if let name = conversation.nicknameOf(senderId) ?? nonBlank(participant?.displayName)
      ?? nonBlank(leftName)
    {
      return .named(name)
    }
    if !KotlinText.isBlank(senderId) {
      return .named("\u{2026}" + lastCodeUnits(of: senderId, count: groupSenderDidTail))
    }
    return .unknown
  }

  /// The row of a conversation whose newest reaction is newer than its last message: "Ana reacted
  /// X" or "You reacted X", at the reaction's time. A direct chat's reactor is the other person
  /// when the DID is theirs and us otherwise; a group's is credited as a message's sender is.
  static func reactionRow(
    _ reaction: ConversationReaction, in conversation: Conversation,
    leftMemberNames: [String: String]
  ) -> ChatItemModel.LastMessage {
    let reactor: ChatItemModel.GroupSender
    if conversation.type == .group {
      reactor = groupPreviewSender(
        conversation: conversation, senderId: reaction.reactorDid,
        leftMemberNames: leftMemberNames)
    } else if let other = conversation.getOtherParticipant(),
      KotlinText.equals(other.userId, reaction.reactorDid)
    {
      reactor = .named(conversation.peerName ?? other.displayName)
    } else {
      reactor = .you
    }
    let text: String
    switch reactor {
    case .you: text = L10n.string(.chatPreviewYouReacted, reaction.emoji)
    case .named, .unknown:
      text = L10n.string(.chatPreviewReacted, reactor.displayName, reaction.emoji)
    }
    return ChatItemModel.LastMessage(
      preview: text, timestamp: Date(timeIntervalSince1970: Double(reaction.at) / 1000))
  }

  /// The row of a direct chat whose newest call is newer than its last message: the call's glyph
  /// and "Voice call" or "Video call", or "Missed call" for an incoming one nobody answered (missed,
  /// declined, cancelled or failed), at the call's time.
  static func callRow(_ call: CallLogEntry) -> ChatItemModel.LastMessage {
    let isVideo = call.media.contains(.video)
    let missed =
      call.direction == .incoming
      && [.missed, .declined, .cancelled, .failed].contains(call.outcome)
    let key: L10nKey = missed ? .callLogMissed : isVideo ? .callLogVideo : .callLogVoice
    return ChatItemModel.LastMessage(
      preview: L10n.string(key),
      icon: isVideo ? .video : .call(outcome: call.outcome, direction: call.direction),
      timestamp: Date(timeIntervalSince1970: Double(call.createdAt) / 1000))
  }

  /// Kotlin's `ifBlank { null }`.
  private static func nonBlank(_ text: String?) -> String? {
    guard let text, !KotlinText.isBlank(text) else { return nil }
    return text
  }

  /// Kotlin's `takeLast(count)`: the last `count` UTF-16 code units. A surrogate cut from its pair
  /// reads as U+FFFD.
  private static func lastCodeUnits(of text: String, count: Int) -> String {
    String(decoding: Array(text.utf16.suffix(count)), as: UTF16.self)
  }
}

extension ChatItemModel {
  /// The row of `conversation` on the Chats and Whistles tabs, as `ChatItem.kt` reads it: the
  /// avatar of its type (the other person of a direct chat, or the unknown person when there is
  /// none; the group's picture; the organisation's logo), its display name, its last message
  /// previewed as `ChatListPreview` says, with the sender of a group's, its unread count, its mute,
  /// and the status chip of a whistle that is not active, of a group we left or were removed from,
  /// or of a connection the other person has not accepted.
  ///
  /// - Parameters:
  ///   - leftMemberNames: for a group, the names of the members who left, by group DID: they are
  ///     no longer participants, and the preview still names them as the sender.
  ///   - wasRemovedFromGroup: for a CLOSED group, its creator removed us rather than we left.
  ///   - now: the moment a connection that is waiting is told from one that expired, in
  ///     milliseconds since 1970.
  public init(
    conversation: Conversation,
    leftMemberNames: [String: String] = [:],
    wasRemovedFromGroup: Bool = false,
    now: Int64 = SystemClock().currentTimeMillis
  ) {
    let avatar: Avatar
    switch conversation.type {
    case .direct:
      if let participant = conversation.getOtherParticipant() {
        avatar = .person(
          name: conversation.peerName ?? participant.displayName,
          imageURL: participant.avatarUrl.flatMap(URL.init(string:)),
          picture: conversation.pictureRef)
      } else {
        avatar = .unknownPerson
      }
    case .group:
      avatar = .group(
        imageURL: conversation.avatarUrl.flatMap(URL.init(string:)),
        picture: conversation.pictureRef)
    case .whistle:
      avatar = .organization(logoURL: conversation.avatarUrl.flatMap(URL.init(string:)))
    case .noteToSelf:
      avatar = .noteToSelf
    }

    let lastMessage =
      conversation.lastCall.map { ChatListPreview.callRow($0) }
      ?? conversation.lastReaction.map {
        ChatListPreview.reactionRow($0, in: conversation, leftMemberNames: leftMemberNames)
      }
      ?? conversation.lastMessage.map { message in
        LastMessage(
          preview: ChatListPreview.attachmentPreviewKey(message).map { L10n.string($0) }
            ?? message.content,
          groupSender: conversation.type == .group
            ? ChatListPreview.groupPreviewSender(
              conversation: conversation, senderId: message.senderId,
              leftMemberNames: leftMemberNames)
            : nil,
          timestamp: Date(timeIntervalSince1970: Double(message.timestamp) / 1000)
        )
      }

    // A whistle says where it stands. A direct conversation wears a chip only while it is the
    // connection the user asked for and the other person has not accepted: waiting while the
    // invitation lives, expired once it has outlived its lifetime; an accepted one is ACTIVE and
    // has none. A CLOSED group says whether we left it or its creator removed us
    // (`docs/protocols/groups.md`, "Leaving and removal").
    let status: StatusChipKind? =
      switch (conversation.type, conversation.status) {
      case (.whistle, .pending): .whistlePending
      case (.whistle, .closed): .whistleClosed
      case (.group, .closed): wasRemovedFromGroup ? .groupRemoved : .groupLeft
      case (.direct, .pending):
        conversation.pendingConnectionState(now: now) == .expired
          ? .connectionExpired : .connectionWaiting
      default: nil
      }

    self.init(
      id: conversation.id,
      title: conversation.isNoteToSelf
        ? L10n.string(.noteToSelfTitle)
        // A request made with a one-time code names no one until the owner accepts
        : conversation.displayName.isEmpty && status != nil
          ? L10n.string(.inviteCodePendingName) : conversation.displayName,
      avatar: avatar,
      lastMessage: lastMessage,
      unreadCount: conversation.unreadCount,
      isMuted: conversation.isMuted,
      // The note is always first, so its pin says nothing
      isPinned: conversation.isPinned && !conversation.isNoteToSelf,
      markedUnread: conversation.markedUnread,
      mentionsUs: conversation.showsMentionMark,
      status: status,
      disappearSecs: conversation.disappearSecs,
      draft: conversation.draftText.flatMap { KotlinText.isBlank($0) ? nil : $0 }
    )
  }
}
