public import NyxProtocol

/// Whether the composer of a conversation offers its attach control and its mic.
///
/// In a direct chat, a group and the note to self the controls depend on the conversation alone,
/// never on what the peer's app has announced: `of`. A whistle thread goes by its organisation's
/// `whistle_features` record instead (`ofWhistle`).
public enum AttachmentSendAvailability: Sendable, Hashable {
  /// No control at all: a conversation that is closed, one whose row has not loaded, or a whistle
  /// thread whose organisation takes none of the control's kinds (`ofWhistle`).
  case hidden

  /// The attach sheet opens.
  case available

  /// The kinds this build's composer sends.
  public static let sentKinds: Set<AttachmentKind> = [.image, .video, .file]

  /// What the composer's hold-to-record mic sends.
  public static let voiceKinds: Set<AttachmentKind> = [.voice]

  /// What a whistle source sends: photos, voice notes and documents. Never video.
  public static let whistleKinds: Set<AttachmentKind> = [.image, .voice, .file]

  /// The availability for `conversation`: `hidden` for a whistle thread (it goes by its own
  /// record, `ofWhistle`), a closed conversation and no conversation, `available` otherwise.
  public static func of(_ conversation: Conversation?) -> AttachmentSendAvailability {
    guard let conversation, conversation.type != .whistle, conversation.status != .closed else {
      return .hidden
    }
    return .available
  }

  /// The availability in a whistle thread, from `support`, the thread's
  /// `whistle_features` record (nil before it has been read), for a control that sends `kinds`:
  /// `available` once the thread is active and its organisation lists `attachments/1` and receives
  /// one of `kinds` that a source sends (`whistleKinds`); `hidden` otherwise. A thread whose record
  /// is unknown or lists no `attachments/1` shows no control at all, rather than a disabled one
  /// with a hint: there is nobody to wait for and nothing to update, only an organisation that has
  /// not turned attachments on.
  public static func ofWhistle(
    _ conversation: Conversation?,
    support: PeerAttachmentSupport?,
    kinds: Set<AttachmentKind> = sentKinds
  ) -> AttachmentSendAvailability {
    guard let conversation, conversation.type == .whistle, conversation.status == .active else {
      return .hidden
    }
    guard case .supported(let receive, _) = support else { return .hidden }
    return receive.contains { kinds.contains($0) && whistleKinds.contains($0) }
      ? .available : .hidden
  }

  /// Whether a whistle thread's composer offers, and takes, an item of `kind`: a kind a source
  /// sends (`whistleKinds`) that the thread's record `support` receives, in an active thread. Never
  /// a video.
  public static func offersInWhistle(
    _ kind: AttachmentKind,
    in conversation: Conversation?,
    support: PeerAttachmentSupport?
  ) -> Bool {
    whistleKinds.contains(kind)
      && ofWhistle(conversation, support: support, kinds: [kind]) == .available
  }
}
