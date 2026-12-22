public import NyxProtocol

extension ReplyToCodec {
  /// Whether the body `bodyOf(_:replyTo:linkPreview:timer:mentions:)` builds for these is over
  /// `MessageText.maxChatTextBytes` once serialised. The budget is checked on the whole object,
  /// never on the text alone.
  ///
  /// A body that cannot be serialised counts as over, so the caller drops the preview.
  public static func isOverBudget(
    _ text: String, replyTo: ReplyTo?, linkPreview: LinkPreview?, timer: ChatTimer? = nil,
    mentions: [Mention] = []
  ) -> Bool {
    switch bodyOf(
      text, replyTo: replyTo, linkPreview: linkPreview, timer: timer, mentions: mentions)
    {
    case .string(let plain):
      return MessageText.isOverChatBudget(plain)
    case .object(let object):
      guard let serialized = object.serialized() else { return true }
      return serialized.utf8.count > MessageText.maxChatTextBytes
    default:
      return true
    }
  }
}
