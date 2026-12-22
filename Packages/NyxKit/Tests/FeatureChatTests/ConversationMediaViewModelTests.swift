import Foundation
import NyxDesignSystem
import NyxDomain
import NyxProtocol
import NyxTestSupport
import Testing

@testable import FeatureChat

/// What the media screen's view model reads and does: nyx-android's
/// `ConversationMediaViewModelTest`. Each tab is a window of the newest rows that grows by a page
/// when the list reaches its end; the rows are mapped as the chat's bubble maps them; a tap goes
/// where the same tap goes in the chat.
@MainActor
@Suite(.timeLimit(.minutes(1)))
final class ConversationMediaViewModelTests {
  private nonisolated static let conversationId = "conversation-1"
  private nonisolated static let ownDid = "did:peer:2.Ez6LSpSelf"
  private nonisolated static let peerDid = "did:peer:2.Ez6LSpAlice"

  /// A repository whose three tabs are feeds a test pushes to, and which keeps the limit of each
  /// window asked for.
  private final class FakeRepository: ConversationMediaRepository, Sendable {
    let media = SupportFeed(ConversationMediaPage<ConversationMediaItem>(items: [], hasMore: false))
    let files = SupportFeed(ConversationMediaPage<ConversationMediaItem>(items: [], hasMore: false))
    let links = SupportFeed(ConversationMediaPage<LinkMessage>(items: [], hasMore: false))
    private let limits = LockedBox<[String]>([])

    var asked: [String] { limits.value }

    func observeMedia(conversationId: String, now: Int64, limit: Int) -> AsyncThrowingStream<
      ConversationMediaPage<ConversationMediaItem>, any Error
    > {
      limits.update { $0.append("media:\(conversationId):\(limit)") }
      return media.stream()
    }

    func observeFiles(conversationId: String, now: Int64, limit: Int) -> AsyncThrowingStream<
      ConversationMediaPage<ConversationMediaItem>, any Error
    > {
      limits.update { $0.append("files:\(conversationId):\(limit)") }
      return files.stream()
    }

    func observeLinkMessages(conversationId: String, now: Int64, limit: Int) -> AsyncThrowingStream<
      ConversationMediaPage<LinkMessage>, any Error
    > {
      limits.update { $0.append("links:\(conversationId):\(limit)") }
      return links.stream()
    }
  }

  private let repository = FakeRepository()
  private let conversation = SupportFeed<Conversation?>(
    ConversationMediaViewModelTests.conversation())
  private let download = StubUseCase<DownloadAttachmentParams, Bool>(true)
  private let cancelDownload = StubUseCase<String, Bool>(true)
  private let errorHandler = RecordingErrorHandler()
  private let export = StubUseCase<ExportAttachmentRequest, ExportAttachmentResult>(
    .offered(options: ExportOptions(actions: [.share], warning: .none)))

  private func makeViewModel(
    conversationId: String = ConversationMediaViewModelTests.conversationId
  ) -> ConversationMediaViewModel {
    let conversation = conversation
    return ConversationMediaViewModel(
      conversationId: conversationId,
      getConversationByIdUseCase: StubUseCase<
        String, AsyncThrowingStream<Conversation?, any Error>
      >(
        answer: { _ in conversation.stream() }),
      observeConversationMediaUseCase: ObserveConversationMediaUseCase(repository: repository),
      downloadAttachmentUseCase: download,
      cancelAttachmentDownloadUseCase: cancelDownload,
      exportAttachmentUseCase: export, globalErrorHandler: errorHandler)
  }

  private nonisolated static func conversation(type: ConversationType = .direct) -> Conversation {
    Conversation(
      id: conversationId, name: nil,
      participants: [
        Participant(
          userId: ownDid, displayName: "Me", avatarUrl: nil, role: .owner, joinedAt: 0,
          isCurrentUser: true),
        Participant(
          userId: peerDid, displayName: "Alice Johnson", avatarUrl: nil, role: .member,
          joinedAt: 0, isCurrentUser: false),
      ],
      lastMessage: nil, unreadCount: 0, isPinned: false, createdAt: 0,
      updatedAt: 0, type: type, status: .active, avatarUrl: nil)
  }

  private nonisolated static func item(
    _ id: String, kind: AttachmentKind = .image, state: TransferState = .available,
    senderId: String = peerDid, timestamp: Int64 = 1_000
  ) -> ConversationMediaItem {
    ConversationMediaItem(
      attachment: Attachment(
        id: id, index: 0, kind: kind, mediaType: kind == .file ? "application/pdf" : "image/jpeg",
        sniffedType: nil, filename: kind == .file ? "\(id).pdf" : nil, size: 1_000, width: 1600,
        height: 900, durationMs: nil, transferState: state, transferredBytes: 0,
        peerFetchState: nil),
      messageId: "message-\(id)", senderId: senderId, messageStatus: .delivered,
      timestamp: timestamp)
  }

  private func shown() async -> ConversationMediaViewModel {
    let viewModel = makeViewModel()
    viewModel.onAppear()
    #expect(await waitUntil { viewModel.state.conversation != nil })
    return viewModel
  }

  // MARK: Reading

  @Test("the Media tab is read on appearing, and the others only once they are chosen")
  func readsMediaFirst() async {
    let viewModel = await shown()
    #expect(await waitUntil { !viewModel.state.media.isLoading })

    #expect(repository.asked == ["media:conversation-1:60"])
    #expect(viewModel.state.links.isLoading)
    #expect(viewModel.state.files.isLoading)

    viewModel.onTabSelected(.files)
    #expect(await waitUntil { !viewModel.state.files.isLoading })
    viewModel.onTabSelected(.links)
    #expect(await waitUntil { !viewModel.state.links.isLoading })
    #expect(viewModel.state.tab == .links)
    #expect(
      repository.asked == [
        "media:conversation-1:60", "files:conversation-1:40", "links:conversation-1:40",
      ])
  }

  @Test("a tab chosen twice is read once")
  func tabReadOnce() async {
    let viewModel = await shown()
    viewModel.onTabSelected(.files)
    viewModel.onTabSelected(.media)
    viewModel.onTabSelected(.files)
    #expect(await waitUntil { !viewModel.state.files.isLoading })
    #expect(repository.asked.filter { $0.hasPrefix("files") }.count == 1)
  }

  @Test("the rows are the items as the chat's bubble draws them, newest first")
  func rowsAreBubbleItems() async throws {
    repository.media.value = ConversationMediaPage(
      items: [Self.item("b", timestamp: 2_000), Self.item("a", senderId: Self.ownDid)],
      hasMore: false)
    let viewModel = await shown()
    try #require(await waitUntil { viewModel.state.media.items.count == 2 })

    let entries = viewModel.state.media.items
    #expect(entries.map(\.item.id) == ["b", "a"])
    #expect(entries.map(\.timestamp) == [2_000, 1_000])
    #expect(entries[0].item.actions.contains(.open))
    #expect(!entries[0].item.isOwn)
    #expect(entries[1].item.isOwn)
    #expect(viewModel.state.media.rowsRead == 2)
  }

  @Test("an item that is not here offers Download, and a file that is offers the export menu")
  func tileActions() async throws {
    repository.media.value = ConversationMediaPage(
      items: [Self.item("remote", state: .remote)], hasMore: false)
    repository.files.value = ConversationMediaPage(
      items: [Self.item("doc", kind: .file)], hasMore: false)
    let viewModel = await shown()
    viewModel.onTabSelected(.files)
    try #require(
      await waitUntil {
        !viewModel.state.media.items.isEmpty && !viewModel.state.files.items.isEmpty
      })
    let tile = try #require(viewModel.state.media.items.first)
    let file = try #require(viewModel.state.files.items.first)

    #expect(tile.item.actions.contains(.download))
    #expect(file.item.actions.contains(.export))
  }

  @Test("a whistle thread never offers the export menu")
  func whistleNoExport() async throws {
    conversation.value = Self.conversation(type: .whistle)
    repository.files.value = ConversationMediaPage(
      items: [Self.item("doc", kind: .file)], hasMore: false)
    let viewModel = makeViewModel()
    viewModel.onAppear()
    viewModel.onTabSelected(.files)
    try #require(await waitUntil { viewModel.state.files.items.count == 1 })
    let file = try #require(viewModel.state.files.items.first)

    #expect(!file.item.actions.contains(.export))
    #expect(viewModel.state.confirmsLinks)
  }

  @Test("a conversation that is not a whistle opens links without asking, once it has loaded")
  func confirmsLinks() async {
    #expect(ConversationMediaUiState().confirmsLinks)
    let viewModel = await shown()
    #expect(!viewModel.state.confirmsLinks)
  }

  // MARK: Paging

  @Test("reaching the end of a full window asks for the next page, once")
  func nextPage() async {
    repository.media.value = ConversationMediaPage(
      items: (0..<60).map { Self.item("i\($0)") }, hasMore: true)
    let viewModel = await shown()
    #expect(await waitUntil { viewModel.state.media.items.count == 60 })

    viewModel.onLoadMore(.media)
    viewModel.onLoadMore(.media)
    #expect(await waitUntil { repository.asked.contains("media:conversation-1:120") })

    // The window grew once: a second ask before its rows arrive is ignored
    #expect(
      repository.asked.filter { $0.hasPrefix("media") } == [
        "media:conversation-1:60", "media:conversation-1:120",
      ])
  }

  @Test("a window that is not full, or has nothing older, is not grown")
  func noPageWhenNothingMore() async {
    repository.media.value = ConversationMediaPage(
      items: (0..<10).map { Self.item("i\($0)") }, hasMore: false)
    let viewModel = await shown()
    #expect(await waitUntil { viewModel.state.media.items.count == 10 })

    viewModel.onLoadMore(.media)
    #expect(repository.asked == ["media:conversation-1:60"])
  }

  @Test("a tab that has not loaded its first page is not grown")
  func noPageWhileLoading() async {
    let viewModel = await shown()
    viewModel.onLoadMore(.links)
    #expect(repository.asked == ["media:conversation-1:60"])
  }

  @Test("a window of messages with no link in it is a sparse match and the list says so")
  func sparseLinks() async {
    repository.links.value = ConversationMediaPage(
      items: (0..<40).map {
        LinkMessage(messageId: "m\($0)", content: "no link here", timestamp: Int64($0))
      }, hasMore: true)
    let viewModel = await shown()
    viewModel.onTabSelected(.links)
    #expect(await waitUntil { !viewModel.state.links.isLoading })

    // No link was found, but older messages exist: it is not the empty state, and the screen asks
    #expect(viewModel.state.links.items.isEmpty)
    #expect(viewModel.state.links.hasMore)
    #expect(viewModel.state.links.rowsRead == 40)
    viewModel.onLoadMore(.links)
    #expect(await waitUntil { repository.asked.contains("links:conversation-1:80") })
  }

  @Test("the links of a window are read out of the messages")
  func linksFound() async {
    repository.links.value = ConversationMediaPage(
      items: [
        LinkMessage(
          messageId: "m1", content: "see https://example.com/a and example.org", timestamp: 5),
        LinkMessage(messageId: "m2", content: "nothing", timestamp: 4),
      ], hasMore: false)
    let viewModel = await shown()
    viewModel.onTabSelected(.links)
    #expect(await waitUntil { viewModel.state.links.items.count == 2 })

    #expect(
      viewModel.state.links.items.map(\.url) == ["https://example.com/a", "https://example.org"])
    #expect(viewModel.state.links.items.map(\.host) == ["example.com", "example.org"])
  }

  // MARK: Taps

  @Test("a tap on a picture opens the viewer, and on Download starts the download")
  func tapsGoWhereTheChatSendsThem() async throws {
    repository.media.value = ConversationMediaPage(
      items: [Self.item("here"), Self.item("far", state: .remote)], hasMore: false)
    let viewModel = await shown()
    try #require(await waitUntil { viewModel.state.media.items.count == 2 })
    var events = viewModel.events.makeAsyncIterator()

    viewModel.onAttachmentAction(viewModel.state.media.items[0].item, .open)
    #expect(
      await events.next()
        == .openAttachmentViewer(conversationId: Self.conversationId, attachmentId: "here"))

    viewModel.onAttachmentAction(viewModel.state.media.items[1].item, .download)
    #expect(await waitUntil { download.calls.count == 1 })
    #expect(download.calls.first?.attachmentId == "far")
  }

  @Test("a download with no connection raises the needs-a-connection banner")
  func downloadNeedsConnection() async throws {
    download.stub(throwing: RequireConnectionUseCase.needsConnection)
    repository.media.value = ConversationMediaPage(
      items: [Self.item("far", state: .remote)], hasMore: false)
    let viewModel = await shown()
    try #require(await waitUntil { viewModel.state.media.items.count == 1 })

    viewModel.onAttachmentAction(viewModel.state.media.items[0].item, .download)

    #expect(await waitUntil { !self.errorHandler.errors.isEmpty })
    #expect(
      errorHandler.errors.map(\.message) == [RequireConnectionUseCase.needsConnection.message])
  }

  @Test("a tap on a file downloads a remote one and raises the export menu of one that is here")
  func fileTap() async throws {
    repository.files.value = ConversationMediaPage(
      items: [Self.item("remote", kind: .file, state: .remote), Self.item("doc", kind: .file)],
      hasMore: false)
    let viewModel = await shown()
    viewModel.onTabSelected(.files)
    try #require(await waitUntil { viewModel.state.files.items.count == 2 })

    viewModel.onFileClicked(viewModel.state.files.items[0].item)
    #expect(await waitUntil { download.calls.count == 1 })

    viewModel.onFileClicked(viewModel.state.files.items[1].item)
    #expect(await waitUntil { viewModel.attachmentExport.state.menu != nil })
  }

  @Test("the back button leaves the screen")
  func back() async {
    let viewModel = makeViewModel()
    var events = viewModel.events.makeAsyncIterator()
    viewModel.onBack()
    #expect(await events.next() == .navigateBack)
  }

  @Test("a conversation deleted under the screen takes the screen with it")
  func conversationGone() async {
    let viewModel = await shown()
    #expect(!viewModel.state.isGone)
    conversation.value = nil
    #expect(await waitUntil { viewModel.state.isGone })
  }

  @Test("a blank conversation id lists nothing and reads nothing")
  func blankConversation() async {
    let viewModel = makeViewModel(conversationId: "")
    viewModel.onAppear()
    viewModel.onTabSelected(.files)
    #expect(!viewModel.state.media.isLoading)
    #expect(!viewModel.state.files.isLoading)
    #expect(repository.asked.isEmpty)
  }

  @Test("a failing read ends the loading state and keeps the screen")
  func failingRead() async {
    let viewModel = ConversationMediaViewModel(
      conversationId: Self.conversationId,
      getConversationByIdUseCase: StubUseCase<
        String, AsyncThrowingStream<Conversation?, any Error>
      >(
        answer: { _ in TestStreams.of(Self.conversation()) }),
      observeConversationMediaUseCase: ObserveConversationMediaUseCase(
        repository: FailingRepository()),
      downloadAttachmentUseCase: download, cancelAttachmentDownloadUseCase: cancelDownload,
      exportAttachmentUseCase: export)
    viewModel.onAppear()
    #expect(await waitUntil { !viewModel.state.media.isLoading })
    #expect(viewModel.state.media.items.isEmpty)
  }

  private struct FailingRepository: ConversationMediaRepository {
    struct Failure: Error {}

    func observeMedia(conversationId: String, now: Int64, limit: Int) -> AsyncThrowingStream<
      ConversationMediaPage<ConversationMediaItem>, any Error
    > { AsyncThrowingStream { $0.finish(throwing: Failure()) } }

    func observeFiles(conversationId: String, now: Int64, limit: Int) -> AsyncThrowingStream<
      ConversationMediaPage<ConversationMediaItem>, any Error
    > { AsyncThrowingStream { $0.finish(throwing: Failure()) } }

    func observeLinkMessages(conversationId: String, now: Int64, limit: Int) -> AsyncThrowingStream<
      ConversationMediaPage<LinkMessage>, any Error
    > { AsyncThrowingStream { $0.finish(throwing: Failure()) } }
  }

  /// A value behind a lock, for a fake that is called off the main actor.
  private final class LockedBox<Value: Sendable>: @unchecked Sendable {
    private let lock = NSLock()
    private var stored: Value

    init(_ value: Value) { stored = value }

    var value: Value { lock.withLock { stored } }

    func update(_ change: (inout Value) -> Void) { lock.withLock { change(&stored) } }
  }
}
