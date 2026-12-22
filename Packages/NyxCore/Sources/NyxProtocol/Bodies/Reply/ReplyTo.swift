/// What a reply quotes: the message it answers, as the sender saw it (`docs/protocols/whistles.md`,
/// "Messages, receipts and the ratchet").
public struct ReplyTo: Sendable, Hashable {
  /// The DIDComm id of the original message, which both sides key their row by.
  public var id: String
  /// The DID the original came from, as the replier knew it.
  public var senderId: String
  /// What the original was, so a quote of a photo can say so without the photo.
  public var kind: ReplyKind
  /// The original's text or caption, at most `ReplyToCodec.maxSnippetCodePoints` code points; nil
  /// for media without a caption. The wire snippet a quote falls back to when the original is not
  /// stored on this device.
  public var text: String?

  public init(id: String, senderId: String, kind: ReplyKind, text: String? = nil) {
    self.id = id
    self.senderId = senderId
    self.kind = kind
    self.text = text
  }
}

/// What the quoted message was. Anything a peer sends that is not one of these reads as `text`.
public enum ReplyKind: String, Sendable, Hashable, CaseIterable {
  case text
  case image
  case voice
  case file

  /// The word the kind travels as.
  public var wire: String { rawValue }

  /// The kind `value` names, or `text` for a missing or unknown one. Compared by code units, as
  /// Kotlin's `==` does.
  public static func fromWire(_ value: String?) -> ReplyKind {
    guard let value else { return .text }
    return allCases.first { $0.wire.utf8.elementsEqual(value.utf8) } ?? .text
  }
}
