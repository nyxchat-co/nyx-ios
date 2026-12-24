/// A message that matched a search query, with what its result row shows around it.
public struct MessageSearchResult: Sendable, Hashable {
  public var messageId: String
  public var conversationId: String
  public var conversationName: String
  public var conversationAvatarUrl: String?
  /// The picture the chat list draws for the conversation.
  public var conversationPicture: AttachmentImageRef?
  public var conversationType: ConversationType
  public var senderName: String
  public var senderId: String
  public var messageContent: String
  public var timestamp: Int64
  public var isFromCurrentUser: Bool

  public init(
    messageId: String,
    conversationId: String,
    conversationName: String,
    conversationAvatarUrl: String?,
    conversationType: ConversationType,
    senderName: String,
    senderId: String,
    messageContent: String,
    timestamp: Int64,
    isFromCurrentUser: Bool,
    conversationPicture: AttachmentImageRef? = nil
  ) {
    self.messageId = messageId
    self.conversationId = conversationId
    self.conversationName = conversationName
    self.conversationAvatarUrl = conversationAvatarUrl
    self.conversationPicture = conversationPicture
    self.conversationType = conversationType
    self.senderName = senderName
    self.senderId = senderId
    self.messageContent = messageContent
    self.timestamp = timestamp
    self.isFromCurrentUser = isFromCurrentUser
  }

  /// A snippet of the message around the first match of `query` by `SearchText`, at most
  /// `maxLength` UTF-16 units of the message unless the match is longer, with `...` where it cuts
  /// the message off.
  ///
  /// The arithmetic is Android's, in UTF-16 units, on the match as written in the message. With
  /// no match the snippet is the message, cut to `maxLength - 3` units plus `...` when it is
  /// longer than `maxLength`. A window never cuts an emoji in two, and always holds the match.
  public func getMatchSnippet(_ query: String, maxLength: Int = 60) -> MatchSnippet {
    let content = Array(messageContent.utf16)

    guard let match = SearchText.matchRanges(messageContent, query: query).first else {
      let truncated =
        content.count > maxLength
        ? Self.text(content, 0, max(0, maxLength - 3)) + "..."
        : messageContent
      return MatchSnippet(beforeMatch: truncated, matchText: "", afterMatch: "")
    }

    let matchIndex = match.lowerBound
    let matchEnd = match.upperBound
    let snippetStart = Self.outsidePair(
      content, max(0, matchIndex - (maxLength - match.count) / 2))
    let snippetEnd = Self.outsidePair(
      content, min(content.count, max(snippetStart + maxLength, matchEnd)))

    let beforeMatch = snippetStart > 0 ? "..." : ""
    let afterMatch = snippetEnd < content.count ? "..." : ""

    return MatchSnippet(
      beforeMatch: beforeMatch + Self.text(content, snippetStart, matchIndex),
      matchText: Self.text(content, matchIndex, matchEnd),
      afterMatch: Self.text(content, matchEnd, snippetEnd) + afterMatch
    )
  }

  public var isGroupMessage: Bool { conversationType == .group }

  /// The UTF-16 units of `units` from `start` up to `end`, cut at both ends of `units`; empty when
  /// they cross. A surrogate split off its pair reads as U+FFFD.
  private static func text(_ units: [UInt16], _ start: Int, _ end: Int) -> String {
    let lower = min(max(start, 0), units.count)
    let upper = min(max(end, lower), units.count)
    return String(decoding: units[lower..<upper], as: UTF16.self)
  }

  /// `index`, moved one on when it falls between the two halves of a surrogate pair.
  private static func outsidePair(_ units: [UInt16], _ index: Int) -> Int {
    guard index > 0, index < units.count, UTF16.isTrailSurrogate(units[index]) else { return index }
    return index + 1
  }
}

/// A snippet with the matching part apart, for highlighting.
public struct MatchSnippet: Sendable, Hashable {
  public var beforeMatch: String
  public var matchText: String
  public var afterMatch: String

  public init(beforeMatch: String, matchText: String, afterMatch: String) {
    self.beforeMatch = beforeMatch
    self.matchText = matchText
    self.afterMatch = afterMatch
  }

  /// Whether the snippet holds a match.
  public var hasMatch: Bool { !matchText.isEmpty }
}
