import NyxProtocol

/// The body of a `navia/1.0/message-edit` frame (`docs/protocols/whistles.md`, "Messages, receipts
/// and the ratchet"): `{"id", "at", "text", "link_preview"?, "mentions"?}`. The target is the
/// message stored under the proven sender and `id`, so only its author can edit it. nyx-android's
/// `MessageEditFrame` and `MessageEditCodec`.
///
/// The frame that carries a body leaves under a fresh id, never the id of the message it edits, or
/// the inbound journal would take it for a duplicate of that message.
///
/// The description says whether there is a preview and nothing else: the words and the id of a
/// message.
public struct MessageEditBody: Sendable, Equatable, CustomStringConvertible {
  private static let fieldID = "id"
  private static let fieldAt = "at"
  private static let fieldText = "text"

  /// The wire id of the message edited.
  public var id: String
  /// The author's counter of the edit: it orders the author's edits of one message.
  public var at: Int64
  /// The new text.
  public var text: String
  /// The new link preview, nil for none: the edited row ends with none.
  public var linkPreview: LinkPreview?
  /// The members the new text names, empty for none: the edited row ends with these and no others.
  public var mentions: [Mention]

  public init(
    id: String, at: Int64, text: String, linkPreview: LinkPreview? = nil,
    mentions: [Mention] = []
  ) {
    self.id = id
    self.at = at
    self.text = text
    self.linkPreview = linkPreview
    self.mentions = mentions
  }

  public var description: String { "MessageEditBody(hasPreview=\(linkPreview != nil))" }

  /// `{"id", "at", "text", "link_preview"?, "mentions"?}`, in that order, with U+0000 removed from
  /// the text. The link preview goes along unless the body would be over
  /// `MessageText.maxChatTextBytes` once serialised, in which case the text and the mentions
  /// still go; a body that cannot be serialised counts as over.
  public func encoded() -> JSONObject {
    let withPreview = body(linkPreview)
    guard linkPreview != nil else { return withPreview }
    guard let serialized = withPreview.serialized(),
      serialized.utf8.count <= MessageText.maxChatTextBytes
    else { return body(nil) }
    return withPreview
  }

  /// The DIDComm document of a `message-edit` frame from `from` to `to`, under a fresh id.
  public func frame(from: String, to: String, id: String = WireLimits.newID()) -> String {
    ControlEnvelope.frame(.messageEdit, body: encoded(), from: from, to: to, id: id)
  }

  private func body(_ preview: LinkPreview?) -> JSONObject {
    var json = JSONObject()
    json.put(Self.fieldID, id)
    json.put(Self.fieldAt, at)
    json.put(Self.fieldText, MessageText.withoutNul(text))
    if let preview {
      json.put(LinkPreviewCodec.fieldLinkPreview, LinkPreviewCodec.toJSON(preview))
    }
    if !mentions.isEmpty {
      json.put(MentionsCodec.fieldMentions, MentionsCodec.toJSON(mentions))
    }
    return json
  }

  /// The edit `body` holds, or nil when the frame is to be dropped: the id breaks the message id
  /// rule, `at` is not a positive JSON integer, or `text` is not a string with something to read
  /// in it, holds U+0000, or is over the chat text budget (`MessageText.isOverChatBudget`). The
  /// limit of the row the frame names, a caption's or a chat text's, is checked when it is
  /// applied.
  ///
  /// The link preview is read with the rules of a chat message's (`LinkPreviewCodec.decode`); one
  /// that breaks them is simply not there. So are the mentions, when any of them breaks
  /// `MentionsCodec.decode` against the new text.
  public static func decode(_ body: JSONValue?) -> MessageEditBody? {
    guard let body = body?.objectValue,
      let id = body.opt(fieldID)?.stringValue, MessageIdRule.isValid(id),
      let at = body.opt(fieldAt)?.integerValue, at > 0,
      let text = body.opt(fieldText)?.stringValue,
      !text.unicodeScalars.contains("\u{0}"), MessageText.hasText(text),
      !MessageText.isOverChatBudget(text)
    else { return nil }
    let preview = body.optJSONObject(LinkPreviewCodec.fieldLinkPreview).flatMap {
      LinkPreviewCodec.decode($0, text: text, isWhistle: false)
    }
    return MessageEditBody(
      id: id, at: at, text: text, linkPreview: preview,
      mentions: MentionsCodec.decode(body.opt(MentionsCodec.fieldMentions), text: text))
  }
}
