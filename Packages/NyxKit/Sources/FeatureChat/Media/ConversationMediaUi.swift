import NyxDesignSystem
import NyxDomain
import NyxL10n
import NyxProtocol

/// The three tabs of a conversation's media screen.
public enum MediaTab: CaseIterable, Hashable, Sendable {
  /// Pictures and videos, a grid of thumbnails.
  case media
  /// The web links found in the text of the conversation's messages.
  case links
  /// Every other attachment but a voice note: a card with its name, size and date.
  case files

  /// The tab's name.
  var labelKey: L10nKey {
    switch self {
    case .media: .mediaTabMedia
    case .links: .mediaTabLinks
    case .files: .mediaTabFiles
    }
  }

  /// What the tab says while it has nothing to list.
  var emptyKey: L10nKey {
    switch self {
    case .media: .mediaEmptyMedia
    case .links: .mediaEmptyLinks
    case .files: .mediaEmptyFiles
    }
  }
}

/// One tab's rows, newest first, as far as its window reaches (`MediaTabRows`).
public struct MediaTabRows<Row: Sendable & Hashable>: Sendable, Hashable {
  public var items: [Row]
  /// The first page has not been read yet.
  public var isLoading: Bool
  /// The conversation holds older rows than the last one here.
  public var hasMore: Bool
  /// How many rows the window returned. It is `items.count` for pictures, videos and files; the
  /// Links tab reads links out of messages, so a larger window that found no new link differs from
  /// the one before by this alone, and a list that watches for the end of its rows keys on it to
  /// ask again.
  public var rowsRead: Int

  public init(
    items: [Row] = [], isLoading: Bool = true, hasMore: Bool = false, rowsRead: Int? = nil
  ) {
    self.items = items
    self.isLoading = isLoading
    self.hasMore = hasMore
    self.rowsRead = rowsRead ?? items.count
  }
}

/// A picture, a video or a file as the media screen draws it: the item as a bubble would draw it,
/// which also says what a tap on it does, and the time of its message (`MediaEntry`).
public struct MediaEntry: Sendable, Hashable, CustomStringConvertible {
  public var item: AttachmentUi
  public var timestamp: Int64

  public init(item: AttachmentUi, timestamp: Int64) {
    self.item = item
    self.timestamp = timestamp
  }

  // Fixed text only: the item's name is what this app keeps out of logs
  public var description: String { "MediaEntry(kind: \(item.kind), state: \(item.state))" }
}

/// A link found in a message's text, as a row of the Links tab (`LinkEntry`).
public struct LinkEntry: Sendable, Hashable, CustomStringConvertible {
  /// Unique in the tab: the message and the link's place in it.
  public var id: String
  /// The message that holds the link, which is also where its thumbnail is asked for.
  public var messageId: String
  /// What opening it opens (`https://` put in front of a bare domain, a scheme in capitals made
  /// lower case).
  public var url: String
  /// The link exactly as the text has it.
  public var shown: String
  /// The site, read from `url` as written and never sent by a peer.
  public var host: String
  /// The stored preview's title; nil when the message has no preview of this link, and in a
  /// whistle thread.
  public var title: String?
  /// The stored preview's description.
  public var pageDescription: String?
  /// The message has a stored thumbnail of this link's preview.
  public var hasThumb: Bool
  /// When the message was sent or received.
  public var timestamp: Int64

  // Fixed text only: the address and the page's words are what this app keeps out of logs
  public var description: String { "LinkEntry(hasPreview: \(title != nil), hasThumb: \(hasThumb))" }

  public init(
    id: String, messageId: String, url: String, shown: String, host: String, title: String?,
    pageDescription: String?, hasThumb: Bool, timestamp: Int64
  ) {
    self.id = id
    self.messageId = messageId
    self.url = url
    self.shown = shown
    self.host = host
    self.title = title
    self.pageDescription = pageDescription
    self.hasThumb = hasThumb
    self.timestamp = timestamp
  }
}

/// What the media screen shows (`ConversationMediaUiState`).
public struct ConversationMediaUiState: Sendable, Hashable {
  public var tab: MediaTab = .media
  /// The conversation the screen is about, nil until it has loaded.
  public var conversation: Conversation?
  /// The conversation was deleted while the screen was open; the screen leaves.
  public var isGone = false
  public var media = MediaTabRows<MediaEntry>()
  public var links = MediaTabRows<LinkEntry>()
  public var files = MediaTabRows<MediaEntry>()

  public init() {}

  /// A link asks before it opens in a whistle thread (over Tor the screen asks too), where it can come from anyone who got hold
  /// of the thread; and until the conversation is known, since it may be one.
  public var confirmsLinks: Bool {
    LinkTapAction.confirmsLinks(
      isWhistle: conversation?.type == .whistle, isConversationLoaded: conversation != nil,
      torForAll: false)
  }

  func content(of tab: MediaTab) -> (isLoading: Bool, hasMore: Bool) {
    switch tab {
    case .media: (media.isLoading, media.hasMore)
    case .links: (links.isLoading, links.hasMore)
    case .files: (files.isLoading, files.hasMore)
    }
  }
}

extension ConversationMediaItem {
  /// This item as the media screen draws it, in `conversation`: the same mapping the chat's bubble
  /// and the viewer use, so the item offers what it offers there. An export is offered in a direct
  /// or group conversation that has loaded and never in a whistle thread
  /// (`docs/protocols/attachments.md`, "On the device").
  func toEntry(conversation: Conversation?) -> MediaEntry {
    let ownDid = conversation?.participants.first { $0.isCurrentUser }?.userId
    let isWhistle = conversation?.type == .whistle
    return MediaEntry(
      item: attachment.toAttachmentUi(
        messageId: messageId,
        isOwn: isOwnMessage(senderId: senderId, currentUserDid: ownDid),
        messageStatus: messageStatus,
        canExport: conversation != nil && !isWhistle,
        isWhistle: isWhistle),
      timestamp: timestamp)
  }
}

/// The most links one message adds to the list: a message can hold thousands, and the rest is in
/// the chat.
let maxLinksPerMessage = 20

/// The links in `message`'s text, in order, each once, with the preview the message was stored with
/// when it is the preview of that link. The text is only read: nothing is fetched or opened, and a
/// preview is whatever the sender's phone put in the message. In a whistle thread a stored preview
/// is never read (the chat shows the domain alone there), so the row carries the host and nothing
/// more.
func linkEntries(of message: LinkMessage, isWhistle: Bool) -> [LinkEntry] {
  let preview = isWhistle ? nil : message.preview
  var seen = Set<String>()
  var entries: [LinkEntry] = []
  for link in LinkDetector.links(message.content) where seen.insert(link.url).inserted {
    if entries.count == maxLinksPerMessage { break }
    let previewOfLink = preview.flatMap { $0.url == link.shown ? $0 : nil }
    entries.append(
      LinkEntry(
        id: "\(message.messageId):\(entries.count)", messageId: message.messageId, url: link.url,
        shown: link.shown, host: LinkDetector.hostOf(link.url), title: previewOfLink?.title,
        pageDescription: previewOfLink?.pageDescription, hasThumb: previewOfLink?.hasThumb == true,
        timestamp: message.timestamp))
  }
  return entries
}
