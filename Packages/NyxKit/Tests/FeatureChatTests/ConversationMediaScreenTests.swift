import Foundation
import NyxDesignSystem
import NyxDomain
import NyxL10n
import NyxProtocol
import SwiftUI
import Testing
import ViewInspector

@testable import FeatureChat

/// What the media screen draws for a state, through its view tree: the tabs, the empty line
/// of each, the spinner while a first page loads, a link's host and date, a file's size and date,
/// and the taps that reach the view model's handlers. The grid's thumbnails are the chat's own
/// tiles, which `AttachmentItemsTests` reads. nyx-android's `ConversationMediaScreenTest`.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ConversationMediaScreenTests {
  private static func content(
    _ state: ConversationMediaUiState, onTab: @escaping (MediaTab) -> Void = { _ in },
    onLoadMore: @escaping (MediaTab) -> Void = { _ in },
    onLink: @escaping (String) -> Void = { _ in },
    onLongLink: @escaping (String) -> Void = { _ in },
    onFile: @escaping (AttachmentUi) -> Void = { _ in }
  ) -> ConversationMediaContent {
    ConversationMediaContent(
      state: state, onBack: {}, onTabSelected: onTab, onAttachmentAction: { _, _ in },
      onFileClick: onFile, onLinkClick: onLink, onLinkLongClick: onLongLink, onLoadMore: onLoadMore)
  }

  private static func loaded<Row: Sendable & Hashable>(
    _ items: [Row] = [], hasMore: Bool = false
  ) -> MediaTabRows<Row> {
    MediaTabRows(items: items, isLoading: false, hasMore: hasMore)
  }

  private static func state(
    tab: MediaTab, media: MediaTabRows<MediaEntry> = loaded(),
    links: MediaTabRows<LinkEntry> = loaded(), files: MediaTabRows<MediaEntry> = loaded()
  ) -> ConversationMediaUiState {
    var state = ConversationMediaUiState()
    state.tab = tab
    state.media = media
    state.links = links
    state.files = files
    return state
  }

  private static func fileEntry(
    _ name: String, state: TransferState = .available, timestamp: Int64 = 1_700_000_000_000
  ) -> MediaEntry {
    let item = ConversationMediaItem(
      attachment: Attachment(
        id: name, index: 0, kind: .file, mediaType: "application/pdf", sniffedType: nil,
        filename: name, size: 2_000_000, width: nil, height: nil, durationMs: nil,
        transferState: state, transferredBytes: 0, peerFetchState: nil),
      messageId: "m-\(name)", senderId: "did:peer:2.Ez6LSpAlice", messageStatus: .delivered,
      timestamp: timestamp)
    return item.toEntry(conversation: nil)
  }

  private static func linkEntry(
    _ id: String, title: String? = nil, url: String = "https://example.com/page"
  ) -> LinkEntry {
    LinkEntry(
      id: id, messageId: "m-\(id)", url: url, shown: url, host: "example.com", title: title,
      pageDescription: nil, hasThumb: false, timestamp: 1_700_000_000_000)
  }

  // MARK: Tabs and empty states

  @Test("the screen is titled and offers the three tabs by name")
  func tabs() throws {
    let tree = try Self.content(Self.state(tab: .media)).inspect()

    _ = try tree.find(text: L10n.string(.mediaScreenTitle))
    for tab in MediaTab.allCases { _ = try tree.find(text: L10n.string(tab.labelKey)) }
  }

  @Test("each tab with nothing to list says so in its own words", arguments: MediaTab.allCases)
  func emptyTabs(tab: MediaTab) throws {
    let tree = try Self.content(Self.state(tab: tab)).inspect()
    _ = try tree.find(text: L10n.string(tab.emptyKey))
  }

  @Test("a tab whose first page has not come shows the spinner and not the empty line")
  func loading() throws {
    var state = Self.state(tab: .media)
    state.media = MediaTabRows()
    let tree = try Self.content(state).inspect()

    #expect(throws: (any Error).self) { _ = try tree.find(text: L10n.string(.mediaEmptyMedia)) }
    _ = try tree.find(ViewType.ProgressView.self)
  }

  @Test("a sparse list that has older messages to read is not the empty state")
  func sparseIsNotEmpty() throws {
    let state = Self.state(tab: .links, links: Self.loaded([], hasMore: true))
    let tree = try Self.content(state).inspect()

    #expect(throws: (any Error).self) { _ = try tree.find(text: L10n.string(.mediaEmptyLinks)) }
    _ = try tree.find(ViewType.ProgressView.self)
  }

  @Test("the subtitle names the conversation")
  func subtitle() throws {
    var state = Self.state(tab: .media)
    var conversation = Conversation(
      id: "c", name: "Team", participants: [], lastMessage: nil, unreadCount: 0, isPinned: false,
      createdAt: 0, updatedAt: 0, type: .group, status: .active, avatarUrl: nil)
    conversation.name = "Team"
    state.conversation = conversation
    let tree = try Self.content(state).inspect()
    _ = try tree.find(text: "Team")
  }

  // MARK: Rows

  @Test("a link row says its title, or the address, and the site with the date")
  func linkRow() throws {
    let state = Self.state(
      tab: .links,
      links: Self.loaded([
        Self.linkEntry("a", title: "A page"), Self.linkEntry("b", url: "https://example.org/x"),
      ]))
    let tree = try Self.content(state).inspect()

    _ = try tree.find(text: "A page")
    _ = try tree.find(text: "https://example.org/x")
    let meta = L10n.string(.mediaLinkMeta, "example.com", mediaDate(1_700_000_000_000))
    #expect(tree.findAll(ViewType.Text.self, where: { (try? $0.string()) == meta }).count == 2)
  }

  @Test("a link whose host looks like another shows the address as the confirmation does")
  func lookAlikeLink() throws {
    let address = "https://\u{0430}pple.com/login"
    let state = Self.state(
      tab: .links, links: Self.loaded([Self.linkEntry("a", url: address)]))
    let tree = try Self.content(state).inspect()

    _ = try tree.find(text: LinkDetector.displayUrl(address).shown)
  }

  @Test("a file row says its name, and its size with the date")
  func fileRow() throws {
    let state = Self.state(tab: .files, files: Self.loaded([Self.fileEntry("report.pdf")]))
    let tree = try Self.content(state).inspect()

    _ = try tree.find(text: "report.pdf")
    _ = try tree.find(
      text: L10n.string(
        .mediaFileMeta, formatShortFileSize(2_000_000), mediaDate(1_700_000_000_000)))
  }

  @Test("choosing a tab reaches the view model's handler")
  func tabTap() throws {
    var chosen: [MediaTab] = []
    let tree = try Self.content(Self.state(tab: .media), onTab: { chosen.append($0) }).inspect()

    try tree.find(
      ViewType.Button.self,
      where: { (try? $0.labelView().find(text: L10n.string(.mediaTabFiles))) != nil }
    )
    .tap()
    #expect(chosen == [.files])
  }

  // MARK: The date of a row

  @Test("a date is short, in the order of the language, with the year")
  func dateFormat() {
    // 14 November 2023, 22:13 UTC
    let moment: Int64 = 1_700_000_000_000
    #expect(mediaDate(moment, locale: Locale(identifier: "en_GB")).contains("2023"))
    #expect(mediaDate(moment, locale: Locale(identifier: "en_GB")).contains("Nov"))
  }

  // MARK: Links out of a message

  private static func message(_ content: String, preview: LinkPreview? = nil) -> LinkMessage {
    LinkMessage(messageId: "m1", content: content, timestamp: 9, preview: preview)
  }

  @Test("each link of a message is listed once, in order, as written and as opened")
  func linksOfAMessage() {
    let entries = linkEntries(
      of: Self.message("a example.com/x b https://example.com/x c example.com/x"),
      isWhistle: false)

    #expect(entries.map(\.url) == ["https://example.com/x"])
    #expect(entries.first?.shown == "example.com/x")
    #expect(entries.first?.id == "m1:0")
  }

  @Test("a message holds at most twenty links in the list")
  func linkCap() {
    let text = (0..<30).map { "https://example.com/\($0)" }.joined(separator: " ")
    let entries = linkEntries(of: Self.message(text), isWhistle: false)
    #expect(entries.count == maxLinksPerMessage)
    #expect(Set(entries.map(\.id)).count == maxLinksPerMessage)
  }

  @Test("the stored preview names the link it is the preview of, and no other")
  func previewOfTheLink() {
    let preview = LinkPreview(
      url: "https://example.com/a", title: "Title", pageDescription: "About", hasThumb: true)
    let entries = linkEntries(
      of: Self.message("https://example.com/a and https://example.org/b", preview: preview),
      isWhistle: false)

    #expect(entries.count == 2)
    #expect(entries[0].title == "Title")
    #expect(entries[0].pageDescription == "About")
    #expect(entries[0].hasThumb)
    #expect(entries[1].title == nil)
    #expect(!entries[1].hasThumb)
  }

  @Test("a whistle thread's link is its domain alone, whatever preview the message carries")
  func whistleLinkIsDomainOnly() {
    let preview = LinkPreview(
      url: "https://example.com/a", title: "Title", pageDescription: "About", hasThumb: true)
    let entries = linkEntries(
      of: Self.message("https://example.com/a", preview: preview), isWhistle: true)

    #expect(entries.count == 1)
    #expect(entries[0].host == "example.com")
    #expect(entries[0].title == nil)
    #expect(entries[0].pageDescription == nil)
    #expect(!entries[0].hasThumb)
  }

  @Test("an address with a user name and no scheme is an email, not a link")
  func emailIsNotALink() {
    #expect(linkEntries(of: Self.message("write ana@example.com"), isWhistle: false).isEmpty)
  }

  @Test("the description of a row names no address or title")
  func descriptionsAreFixed() {
    let entry = Self.linkEntry("a", title: "Secret title")
    #expect(!entry.description.contains("Secret"))
    #expect(!entry.description.contains("example"))
  }
}
