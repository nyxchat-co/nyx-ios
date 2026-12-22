import Foundation
import NyxDesignSystem
import NyxDomain
import NyxFoundation
import NyxL10n
import NyxProtocol
import Observation

/// What the media screen asks its host to do.
public enum ConversationMediaEvent: Hashable, Sendable {
  /// Leave the screen: `navigationHandler.navigateUp()`.
  case navigateBack
  /// Open the viewer on a picture or a video of the conversation:
  /// `navigate(Destinations.attachmentViewerRoute(conversationId, attachmentId))`, single top.
  case openAttachmentViewer(conversationId: String, attachmentId: String)
}

/// Drives a conversation's "Media, links and files" screen: three lists of the conversation's
/// own messages, newest first, each a window that grows by a page when the user scrolls to its
/// end.
///
/// A tab is read when it is first chosen and kept up to date while the screen is open: a download
/// that lands changes its tile, a message that is deleted leaves the list. What a tab lists comes
/// from the database alone, by the conversation's id, so a hidden conversation is reached only
/// through its own chat, which opened this screen; nothing is fetched for a link.
///
/// A tap goes where the same tap goes in the chat: the viewer for a picture or a video that is
/// here, the download for an item that is not (what the user starts by a tap, over the automatic
/// downloads' rules), the export menu for a file (`attachmentExport`, which a whistle thread never
/// offers). A link opens in the screen, which asks first in a whistle thread (`confirmsLinks`).
///
/// Nothing starts in `init`: the screen calls `onAppear()`, which starts the observation once.
/// A tab's window is a stream of its own, and a larger window is a new stream: the old one is
/// stopped first.
@MainActor
@Observable
public final class ConversationMediaViewModel: BaseViewModel {
  public private(set) var state = ConversationMediaUiState()

  /// The conversation whose media the screen lists: Android's `conversationId` navigation
  /// argument.
  public let conversationId: String

  @ObservationIgnored private let getConversationByIdUseCase:
    any UseCase<String, AsyncThrowingStream<Conversation?, any Error>>
  @ObservationIgnored private let observeConversationMediaUseCase: ObserveConversationMediaUseCase
  @ObservationIgnored private let downloadAttachmentUseCase:
    any UseCase<DownloadAttachmentParams, Bool>
  @ObservationIgnored private let cancelAttachmentDownloadUseCase: any UseCase<String, Bool>
  @ObservationIgnored private let exportAttachmentUseCase:
    any UseCase<ExportAttachmentRequest, ExportAttachmentResult>
  /// How a link message becomes its entries; runs off the main actor.
  @ObservationIgnored private let linkEntriesOf: @Sendable (LinkMessage, Bool) -> [LinkEntry]
  @ObservationIgnored private let eventSource = ViewModelEvents<ConversationMediaEvent>()
  @ObservationIgnored private let messageSource = ViewModelEvents<L10nKey>()

  /// "Open with", "Share" and "Save to device" of a file or a picture here
  /// (`docs/protocols/attachments.md`, "On the device"). Its refusals and its "Saved" go out as
  /// `transientMessages`.
  @ObservationIgnored public private(set) lazy var attachmentExport = AttachmentExportController(
    scope: self,
    exportAttachment: exportAttachmentUseCase,
    onMessage: { [weak self] message in self?.messageSource.send(message) })

  /// How many rows each tab asks for; grown by a page at a time.
  @ObservationIgnored private var windows = Dictionary(
    uniqueKeysWithValues: MediaTab.allCases.map { ($0, ConversationMediaViewModel.pageSize($0)) })
  /// How many rows each tab's last page held (`MediaTabRows.rowsRead`): a window is full when it
  /// holds as many as it asked for.
  @ObservationIgnored private var loaded = Dictionary(
    uniqueKeysWithValues: MediaTab.allCases.map { ($0, 0) })
  @ObservationIgnored private var started: Set<MediaTab> = []
  @ObservationIgnored private var readers: [MediaTab: Task<Void, Never>] = [:]
  /// The last page of each tab as the database gave it, mapped again when the conversation changes.
  @ObservationIgnored private var mediaPage: ConversationMediaPage<ConversationMediaItem>?
  @ObservationIgnored private var filesPage: ConversationMediaPage<ConversationMediaItem>?
  @ObservationIgnored private var linksPage: ConversationMediaPage<LinkMessage>?
  @ObservationIgnored private var hasAppeared = false

  public init(
    conversationId: String,
    getConversationByIdUseCase: any UseCase<
      String, AsyncThrowingStream<Conversation?, any Error>
    >,
    observeConversationMediaUseCase: ObserveConversationMediaUseCase,
    downloadAttachmentUseCase: any UseCase<DownloadAttachmentParams, Bool>,
    cancelAttachmentDownloadUseCase: any UseCase<String, Bool>,
    exportAttachmentUseCase: any UseCase<ExportAttachmentRequest, ExportAttachmentResult>,
    linkEntriesOf: (@Sendable (LinkMessage, Bool) -> [LinkEntry])? = nil,
    globalErrorHandler: (any ErrorHandler)? = nil
  ) {
    self.conversationId = conversationId
    self.getConversationByIdUseCase = getConversationByIdUseCase
    self.observeConversationMediaUseCase = observeConversationMediaUseCase
    self.downloadAttachmentUseCase = downloadAttachmentUseCase
    self.cancelAttachmentDownloadUseCase = cancelAttachmentDownloadUseCase
    self.exportAttachmentUseCase = exportAttachmentUseCase
    self.linkEntriesOf = linkEntriesOf ?? { linkEntries(of: $0, isWhistle: $1) }
    super.init(logCategory: .attachments, globalErrorHandler: globalErrorHandler)
  }

  /// What the screen asks its host to do.
  public var events: AsyncStream<ConversationMediaEvent> { eventSource.stream }

  /// One-shot notices, as string keys the screen resolves in the user's language.
  public var transientMessages: AsyncStream<L10nKey> { messageSource.stream }

  /// Rows asked for by a first page and by each page after it: 3 columns of the grid by 20 rows.
  public static let mediaPage = 60
  /// Rows of a file list; a link list counts the messages it reads links out of.
  public static let listPage = 40

  static func pageSize(_ tab: MediaTab) -> Int { tab == .media ? mediaPage : listPage }

  /// The screen has appeared: starts the Media tab and the conversation the first time, as
  /// Android's `init` does, and does nothing on later calls.
  public func onAppear() {
    guard !hasAppeared else { return }
    hasAppeared = true
    if KotlinText.isBlank(conversationId) {
      state.media.isLoading = false
      state.links.isLoading = false
      state.files.isLoading = false
    } else {
      observeConversation()
      start(.media)
    }
  }

  private func observeConversation() {
    launchWithErrorHandling { [self] in
      var seen = false
      do {
        for try await found in try await getConversationByIdUseCase(conversationId) {
          state.conversation = found
          seen = seen || found != nil
          // A conversation deleted while the screen is open takes the screen with it
          state.isGone = seen && found == nil
          // What an entry offers follows the conversation: its kind and whose items are ours
          await publishAll()
        }
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        // The type only: an error's description can carry what it was about
        log.warning("Could not observe the conversation: \(errorTypeName(error))")
      }
    }
  }

  /// Reads `tab`'s first page, once, and keeps it up to date.
  private func start(_ tab: MediaTab) {
    guard started.insert(tab).inserted else { return }
    read(tab)
  }

  /// Follows `tab`'s window: the stream of the limit it has now, which a larger limit replaces.
  private func read(_ tab: MediaTab) {
    readers[tab]?.cancel()
    let limit = windows[tab] ?? Self.pageSize(tab)
    readers[tab] = launchWithErrorHandling { [self] in
      do {
        switch tab {
        case .media:
          for try await page in observeConversationMediaUseCase.media(
            conversationId: conversationId, limit: limit)
          {
            try Task.checkCancellation()
            guard page != mediaPage else { continue }
            mediaPage = page
            await publish(.media)
          }
        case .files:
          for try await page in observeConversationMediaUseCase.files(
            conversationId: conversationId, limit: limit)
          {
            try Task.checkCancellation()
            guard page != filesPage else { continue }
            filesPage = page
            await publish(.files)
          }
        case .links:
          for try await page in observeConversationMediaUseCase.linkMessages(
            conversationId: conversationId, limit: limit)
          {
            try Task.checkCancellation()
            guard page != linksPage else { continue }
            linksPage = page
            await publish(.links)
          }
        }
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        // The type only: an error's description can carry what it was about
        log.warning("Could not read a tab: \(errorTypeName(error))")
        finishLoading(tab)
      }
    }
  }

  private func finishLoading(_ tab: MediaTab) {
    switch tab {
    case .media: state.media.isLoading = false
    case .links: state.links.isLoading = false
    case .files: state.files.isLoading = false
    }
  }

  private func publishAll() async {
    for tab in MediaTab.allCases { await publish(tab) }
  }

  /// `tab`'s last page as the rows its list draws, mapped off the main actor (the link detector's
  /// regex runs over every message of the window, and each re-read of the window would run it on
  /// the main thread). A page equal to the one before is not mapped again, as when the database
  /// re-reads the window for a write elsewhere (`read(_:)`).
  private func publish(_ tab: MediaTab) async {
    let conversation = state.conversation
    switch tab {
    case .media:
      guard let page = mediaPage else { return }
      let items = await Self.offMain { page.items.map { $0.toEntry(conversation: conversation) } }
      guard mediaPage == page, state.conversation == conversation else { return }
      state.media = MediaTabRows(
        items: items, isLoading: false, hasMore: page.hasMore, rowsRead: page.items.count)
      loaded[.media] = page.items.count
    case .files:
      guard let page = filesPage else { return }
      let items = await Self.offMain { page.items.map { $0.toEntry(conversation: conversation) } }
      guard filesPage == page, state.conversation == conversation else { return }
      state.files = MediaTabRows(
        items: items, isLoading: false, hasMore: page.hasMore, rowsRead: page.items.count)
      loaded[.files] = page.items.count
    case .links:
      guard let page = linksPage else { return }
      let isWhistle = conversation?.type == .whistle
      let linkEntriesOf = linkEntriesOf
      let items = await Self.offMain {
        page.items.flatMap { linkEntriesOf($0, isWhistle) }
      }
      guard linksPage == page, state.conversation == conversation else { return }
      state.links = MediaTabRows(
        items: items, isLoading: false, hasMore: page.hasMore, rowsRead: page.items.count)
      loaded[.links] = page.items.count
    }
  }

  /// `work` on a thread of the shared pool, not the main actor.
  private static func offMain<Result: Sendable>(_ work: @escaping @Sendable () -> Result) async
    -> Result
  {
    await Task.detached(priority: .userInitiated, operation: work).value
  }

  /// A tap on a tab. Its first page is read the first time it is chosen.
  public func onTabSelected(_ tab: MediaTab) {
    state.tab = tab
    if !KotlinText.isBlank(conversationId) { start(tab) }
  }

  /// The list of `tab` reached its last rows: the next page is asked for, once. A window that is
  /// not full has nothing more to give, and one that was just grown is not grown again before its
  /// rows arrive.
  public func onLoadMore(_ tab: MediaTab) {
    let content = state.content(of: tab)
    let window = windows[tab] ?? Self.pageSize(tab)
    if content.isLoading || !content.hasMore || (loaded[tab] ?? 0) < window { return }
    windows[tab] = window + Self.pageSize(tab)
    read(tab)
  }

  /// A tap on a tile, or on the control inside it. Each action goes where the chat sends it: the
  /// download and its stop to the transfer layer, a picture or a video to the viewer, the export
  /// menu to `attachmentExport`. A send's Cancel and Retry, and a voice note's Play, are the
  /// chat's.
  public func onAttachmentAction(_ item: AttachmentUi, _ action: AttachmentAction) {
    switch action {
    case .download: download(item.id)
    case .cancelDownload: cancelDownload(item.id)
    case .open: openViewer(item.id)
    case .export: attachmentExport.open(item)
    case .cancel, .retry, .play: break
    }
  }

  /// A tap on a file card: the download for a file that is not here, the export menu for one that
  /// is and may leave the app; nothing for the rest (a whistle thread's file, one still moving).
  public func onFileClicked(_ item: AttachmentUi) {
    if item.actions.contains(.download) {
      onAttachmentAction(item, .download)
    } else if item.actions.contains(.export) {
      onAttachmentAction(item, .export)
    }
  }

  private func download(_ attachmentId: String) {
    if KotlinText.isBlank(attachmentId) { return }
    launchWithErrorHandling(showGlobalBanner: true) { [self] in
      if !(try await downloadAttachmentUseCase(DownloadAttachmentParams(attachmentId: attachmentId)))
      {
        log.debug("Attachment not handed to the download job")
      }
    }
  }

  private func cancelDownload(_ attachmentId: String) {
    if KotlinText.isBlank(attachmentId) { return }
    launchWithErrorHandling { [self] in
      if !(try await cancelAttachmentDownloadUseCase(attachmentId)) {
        log.debug("Attachment download not stopped: no longer downloading")
      }
    }
  }

  /// Opens the viewer on a picture or a video of this conversation; it pages through that
  /// message's pictures and videos.
  private func openViewer(_ attachmentId: String) {
    if KotlinText.isBlank(attachmentId) || KotlinText.isBlank(conversationId) { return }
    eventSource.send(
      .openAttachmentViewer(conversationId: conversationId, attachmentId: attachmentId))
  }

  public func onBack() {
    eventSource.send(.navigateBack)
  }

  /// Stops the tabs' streams with the screen.
  public override func onCleared() {
    super.onCleared()
    for reader in readers.values { reader.cancel() }
  }
}
