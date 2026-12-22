/// The `reply_to` object of a reply and the body it travels in (`docs/protocols/whistles.md`,
/// "Messages, receipts and the ratchet"): `{"text": "...", "reply_to": {"id", "from", "kind",
/// "text"?}, "link_preview": {...}?, "timer": {...}?, "mentions": [...]?}`: the port of
/// nyx-android's `domain/model/ReplyToCodec.kt`. A plain message keeps its string body, so its
/// frame is unchanged. A message with a link preview (`LinkPreviewCodec`), a `timer`
/// (`ChatTimerCodec`) or `mentions` (`MentionsCodec`) travels as an object too, with or without a
/// reply.
public enum ReplyToCodec {
  /// The longest snippet a quote carries, in code points, so a quote of a long message stays small.
  public static let maxSnippetCodePoints = 160

  /// The longest sender DID a quote carries, the organisation gateway's limit for a `from`.
  public static let maxDIDBytes = 2048

  public static let fieldText = "text"
  public static let fieldReplyTo = "reply_to"
  private static let fieldID = "id"
  private static let fieldFrom = "from"
  private static let fieldKind = "kind"

  /// `replyTo` as its `reply_to` JSON object.
  public static func toJSON(_ replyTo: ReplyTo) -> JSONObject {
    var json = JSONObject()
    json.put(fieldID, replyTo.id)
    json.put(fieldFrom, replyTo.senderId)
    json.put(fieldKind, replyTo.kind.wire)
    if let snippet = replyTo.text.map(snippetOf), !snippet.isEmpty { json.put(fieldText, snippet) }
    return json
  }

  /// `replyTo` as the `reply_to` JSON text the database keeps, or nil where org.json cannot write
  /// it back (`toString()` returns null); a quote of strings always can.
  public static func encode(_ replyTo: ReplyTo) -> String? {
    toJSON(replyTo).serialized()
  }

  /// The reply a `reply_to` JSON text holds, or nil when it names no id. An unknown kind reads as
  /// text, a missing sender as empty, and the snippet is cut to `maxSnippetCodePoints` whatever
  /// the peer sent.
  public static func decode(_ json: String?) -> ReplyTo? {
    guard let json, !JavaText.isKotlinBlank(json) else { return nil }
    guard let parsed = parseWholeObject(json) else { return nil }
    return decode(parsed)
  }

  /// The reply a `reply_to` JSON object holds, or nil when it names no id.
  public static func decode(_ json: JSONObject) -> ReplyTo? {
    guard let id = json.opt(fieldID)?.stringValue, MessageIdRule.isValid(id) else { return nil }
    let from = json.opt(fieldFrom)?.stringValue ?? ""
    // The gateway refuses a DID longer than this, so a longer one is not a sender we know
    if from.utf8.count > maxDIDBytes { return nil }
    let snippet = json.opt(fieldText)?.stringValue.map(snippetOf)
    return ReplyTo(
      id: id,
      senderId: from,
      kind: ReplyKind.fromWire(json.opt(fieldKind)?.stringValue),
      text: snippet.flatMap { $0.isEmpty ? nil : $0 })
  }

  /// The body of an outgoing basic message: `text` itself for a plain message, and an object for a
  /// reply, a message with a link preview, one with a `timer` or one with `mentions`. U+0000 is removed from every
  /// string.
  public static func bodyOf(
    _ text: String, replyTo: ReplyTo?, linkPreview: LinkPreview? = nil, timer: ChatTimer? = nil,
    mentions: [Mention] = []
  ) -> JSONValue {
    let clean = WireLimits.withoutNul(text)
    // Whatever the caller holds, only what holds against the text that leaves goes out
    let mentions = MentionsCodec.validated(mentions, text: clean)
    if replyTo == nil && linkPreview == nil && timer == nil && mentions.isEmpty {
      return .string(clean)
    }
    var body = JSONObject()
    body.put(fieldText, clean)
    if var quote = replyTo {
      quote.text = quote.text.map(WireLimits.withoutNul)
      body.put(fieldReplyTo, toJSON(quote))
    }
    if let linkPreview {
      body.put(LinkPreviewCodec.fieldLinkPreview, LinkPreviewCodec.toJSON(linkPreview))
    }
    if let timer { body.put(ChatTimerCodec.fieldTimer, ChatTimerCodec.toJSON(timer)) }
    if !mentions.isEmpty { body.put(MentionsCodec.fieldMentions, MentionsCodec.toJSON(mentions)) }
    return .object(body)
  }

  /// An incoming body split into its text, its reply, its link preview, its timer and its mentions.
  public struct SplitBody: Sendable, Hashable {
    public var text: String
    public var replyTo: ReplyTo?
    public var linkPreview: LinkPreview?
    public var timer: ChatTimer?
    public var mentions: [Mention]

    public init(
      text: String, replyTo: ReplyTo?, linkPreview: LinkPreview? = nil, timer: ChatTimer? = nil,
      mentions: [Mention] = []
    ) {
      self.text = text
      self.replyTo = replyTo
      self.linkPreview = linkPreview
      self.timer = timer
      self.mentions = mentions
    }
  }

  /// An incoming basic-message body split into its text, the reply it carries, its link preview
  /// and its timer.
  ///
  /// Only a whole JSON object with a string `text` and an object `reply_to`, `link_preview` or
  /// `timer` or array `mentions` counts as such a body; everything else, including a user's own text that happens to
  /// be JSON, is returned verbatim with nothing else. A `reply_to` without a usable id leaves the
  /// text alone and no quote. A `link_preview` that breaks `LinkPreviewCodec.decode`'s rules, or
  /// any in a whistle thread (`isWhistle`), is dropped and the text kept. A `timer` is read as a
  /// content message's is (`ChatTimerCodec.ofMessage`): one that cannot be read is absent, and a
  /// whistle's is ignored, because a whistle's timer is device-local and nothing on the wire sets
  /// it. `mentions` are kept only in a group (`isGroup`) and only when the whole array passes
  /// `MentionsCodec.decode`; otherwise the text stays and there are none.
  public static func splitBody(
    _ bodyText: String, isWhistle: Bool = false, isGroup: Bool = false
  ) -> SplitBody {
    let verbatim = SplitBody(text: bodyText, replyTo: nil)
    let trimmed = String(JavaText.kotlinTrim(bodyText))
    guard trimmed.utf16.first == 0x7B else { return verbatim }
    guard let object = parseWholeObject(trimmed) else { return verbatim }
    guard let text = object.opt(fieldText)?.stringValue else { return verbatim }
    let quote = object.opt(fieldReplyTo)?.objectValue
    let preview = object.opt(LinkPreviewCodec.fieldLinkPreview)?.objectValue
    let timer = object.opt(ChatTimerCodec.fieldTimer)?.objectValue
    let mentions = object.opt(MentionsCodec.fieldMentions)?.arrayValue
    if quote == nil && preview == nil && timer == nil && mentions == nil { return verbatim }
    return SplitBody(
      text: text,
      replyTo: quote.flatMap { decode($0) },
      linkPreview: preview.flatMap {
        LinkPreviewCodec.decode($0, text: text, isWhistle: isWhistle)
      },
      timer: isWhistle ? nil : ChatTimerCodec.ofMessage(timer.map(JSONValue.object)),
      mentions: isGroup ? MentionsCodec.decode(mentions.map(JSONValue.array), text: text) : [])
  }

  /// `text` cut to `maxSnippetCodePoints` code points, never inside a surrogate pair.
  public static func snippetOf(_ text: String) -> String {
    let scalars = text.unicodeScalars
    guard scalars.count > maxSnippetCodePoints else { return text }
    return String(String.UnicodeScalarView(scalars.prefix(maxSnippetCodePoints)))
  }

  // org.json is lenient (comments, single quotes, unquoted words, trailing text) and recursive, so
  // the text must pass JsonText's strict, bounded check first, and a value only counts when the
  // tokener has nothing left after it, the same rule the inbound pipeline applies to bodies.
  private static func parseWholeObject(_ text: String) -> JSONObject? {
    let trimmed = String(JavaText.kotlinTrim(text))
    guard JsonText.isStrictBounded(trimmed) else { return nil }
    var tokener = JSONTokener(trimmed)
    guard let value = try? tokener.nextValue(), !tokener.hasMore else { return nil }
    return value.objectValue
  }
}
