import Foundation
import NyxDesignSystem
import NyxDomain
import NyxL10n

/// A whistle as the Whistles tab's `ChatItem` draws it: what Android's `ChatItem` reads off a
/// `WHISTLE` conversation.
///
/// The title is the conversation's display name; the avatar is the organisation's logo, an https
/// one only (`OrgLogo`); the preview is the last message's text, or for an attachment without a
/// caption the name of its kind (`attachmentPreviewRes`); and the status chip says a whistle is
/// pending or closed, and nothing for an active one.
enum WhistleRow {
  static func model(_ conversation: Conversation) -> ChatItemModel {
    ChatItemModel(
      id: conversation.id,
      title: conversation.displayName,
      avatar: .organization(logoURL: OrgLogo.safeLogoURL(conversation.avatarUrl)),
      lastMessage: conversation.lastMessage.map { message in
        ChatItemModel.LastMessage(
          preview: previewKey(message).map { L10n.string($0) } ?? message.content,
          timestamp: Date(timeIntervalSince1970: TimeInterval(message.timestamp) / 1000)
        )
      },
      unreadCount: conversation.unreadCount,
      isMuted: conversation.isMuted,
      isPinned: conversation.isPinned,
      markedUnread: conversation.markedUnread,
      status: statusChip(conversation.status)
    )
  }

  /// The chip of a whistle's status (`WhistleStatusChip`): pending and closed have one.
  static func statusChip(_ status: ConversationStatus) -> StatusChipKind? {
    switch status {
    case .pending: .whistlePending
    case .closed: .whistleClosed
    case .active: nil
    }
  }

  /// The name of an attachment's kind that stands in for a blank text (`attachmentPreviewRes`),
  /// or nil when the message's own text is the preview.
  static func previewKey(_ message: Message) -> L10nKey? {
    guard KotlinText.isBlank(message.content) else { return nil }
    switch message.type {
    case .image: return .attachmentPreviewPhoto
    case .video: return .attachmentPreviewVideo
    case .audio: return .attachmentPreviewVoice
    case .file: return .attachmentPreviewFile
    case .text, .location, .system: return nil
    }
  }
}
