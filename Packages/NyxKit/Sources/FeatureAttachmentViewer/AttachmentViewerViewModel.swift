import AVFoundation
import NyxDesignSystem
import NyxDomain
import NyxFoundation
import NyxL10n
import NyxProtocol
import Observation

/// The facts of one item that the Info sheet lists.
public struct AttachmentDetails: Equatable, Sendable {
  public var size: Int64
  public var mediaType: String
  public var width: Int?
  public var height: Int?
}

/// What the viewer shows and offers of the message that holds its items.
public struct ViewerMessage: Equatable, Sendable {
  public var id: String
  public var sender: String?
  public var isOwn: Bool
  /// When it was sent or received, in milliseconds.
  public var sentAt: Int64
  public var caption: String?
  public var details: [String: AttachmentDetails]
  public var canReply: Bool
  public var canForward: Bool
  public var canDelete: Bool
  /// Whether the chat's quick reactions are offered, under the rules the chat reacts by.
  public var canReact: Bool
  /// Our own DID in this conversation, which tells our reaction from the others'.
  public var ownDid: String?
  public var canDeleteForEveryone: Bool
  public var isWhistle: Bool
}

/// The sheet that is up over the viewer.
public enum ViewerSheet: Sendable, Hashable {
  case menu
  case reactions
  case info
  case forward
  case delete
}

/// What the viewer shows (`docs/protocols/attachments.md`, "On the device").
public struct AttachmentViewerUiState {
  /// The item as a bubble would draw it, which also says whether it can be opened; nil while it
  /// loads, and once it is gone.
  public var item: AttachmentUi?
  /// The pictures and videos of the item's message, in message order, the item among them: the
  /// pages the viewer swipes through, and none other than this message's.
  public var items: [AttachmentUi]
  /// Where `item` stands in `items`.
  public var index: Int
  /// The conversation has not answered yet.
  public var isLoading = true
  /// The open player of a video, for the screen's video surface to attach to.
  public var player: (any AttachmentMediaPlayer)?
  /// Where that player stands.
  public var playback: PlaybackUi?
  /// The item is a received view-once photo or video: the screen is blanked while it is captured,
  /// offers no export, and the item is shown once.
  public var viewOnce = false
  /// What the viewer says of the message that holds the item; nil while it loads.
  public var message: ViewerMessage?
  /// The sheet that is up, if any.
  public var sheet: ViewerSheet?

  public init(
    item: AttachmentUi? = nil, isLoading: Bool = true,
    player: (any AttachmentMediaPlayer)? = nil, playback: PlaybackUi? = nil,
    items: [AttachmentUi]? = nil, index: Int = 0, viewOnce: Bool = false,
    message: ViewerMessage? = nil, sheet: ViewerSheet? = nil
  ) {
    self.viewOnce = viewOnce
    self.message = message
    self.sheet = sheet
    self.item = item
    self.items = items ?? item.map { [$0] } ?? []
    self.index = index
    self.isLoading = isLoading
    self.player = player
    self.playback = playback
  }

  /// The item is not here: deleted under the viewer, or never in this conversation.
  public var isMissing: Bool { item == nil && !isLoading }
}

/// Where the viewer was opened from, set by each call site.
public enum AttachmentViewerOrigin: String, Hashable, Sendable, CaseIterable {
  /// The chat's own thread, which the viewer sits on.
  case chat
  /// The media, links and files gallery of the conversation.
  case gallery

  /// Whether the viewer offers "Show in chat": not when the chat is already the screen below.
  public var offersShowInChat: Bool { self != .chat }
}

/// What the viewer asks its host to do.
public enum AttachmentViewerEvent: Hashable, Sendable {
  /// Leave the viewer: `navigationHandler.navigateUp()`.
  case navigateBack
  /// Leave the viewer for the chat under it, which takes the request left in `ViewerChatRequests`.
  case openChat(String)
  /// Open the conversation's media screen.
  case openConversationMedia(String)
}

/// Drives the attachment viewer: one image or video of a conversation, found by its local id in
/// the conversation's messages, which the viewer keeps observing so a download that finishes under
/// it shows the content, and a message deleted under it empties the screen. The pictures and
/// videos of the same message are its other pages; the viewer never pages into another message.
///
/// A video plays as soon as it can be opened, a download in progress included (the attachments
/// protocol, progressive playback), once per screen: after the player fails, or the app lock
/// releases it under the screen, the control shows it gone and the next start is the user's tap, so
/// a download's progress never reopens a player on its own. The player is released when the screen
/// leaves (`clear()`).
///
/// Nothing starts in `init`: the screen calls `onAppear()`, which starts the observation once.
@MainActor
@Observable
public final class AttachmentViewerViewModel: BaseViewModel {
  public private(set) var state = AttachmentViewerUiState()

  /// The conversation the item belongs to: Android's `conversationId` navigation argument.
  public let conversationId: String
  /// The item's local id: Android's `attachmentId` navigation argument.
  public let attachmentId: String
  /// Where the viewer was opened from, which decides its "Show in chat" item.
  public let origin: AttachmentViewerOrigin

  @ObservationIgnored private let getChatMessagesUseCase: GetChatMessagesUseCase
  @ObservationIgnored private let getConversationByIdUseCase:
    any UseCase<String, AsyncThrowingStream<Conversation?, any Error>>
  @ObservationIgnored private let downloadAttachmentUseCase:
    any UseCase<DownloadAttachmentParams, Bool>
  @ObservationIgnored private let exportAttachmentUseCase:
    any UseCase<ExportAttachmentRequest, ExportAttachmentResult>
  @ObservationIgnored private let openAttachmentPlayerUseCase: OpenAttachmentPlayerUseCase
  @ObservationIgnored private let closeAttachmentPlayerUseCase: CloseAttachmentPlayerUseCase
  @ObservationIgnored private let openViewOnceUseCase: any UseCase<String, Bool>
  @ObservationIgnored private let consumeViewOnceUseCase: any UseCase<String, Void>
  @ObservationIgnored private let deleteMessagesUseCase: DeleteMessagesUseCase
  @ObservationIgnored private let observeChatSetup: ObserveChatSetupUseCase
  /// Whether this device can write in the chat, and the last values of the item's observation.
  @ObservationIgnored private var takesActions = true
  @ObservationIgnored private var latest: (conversation: Conversation?, holder: Message?)?
  @ObservationIgnored private let makeMediaPlayer:
    @MainActor (AVPlayer) -> any AttachmentMediaPlayer
  @ObservationIgnored private let clock: any Clock<Duration>
  @ObservationIgnored private let chatRequests: ViewerChatRequests
  @ObservationIgnored private let eventSource = ViewModelEvents<AttachmentViewerEvent>()
  @ObservationIgnored private let messageSource = ViewModelEvents<L10nKey>()

  /// "Share" and "Save to device" of the item on screen
  /// (`docs/protocols/attachments.md`, "On the device"), from the header's menu. Its refusals and
  /// its "Saved" go out as `transientMessages`.
  @ObservationIgnored public private(set) lazy var attachmentExport = AttachmentExportController(
    scope: self,
    exportAttachment: exportAttachmentUseCase,
    onMessage: { [weak self] message in self?.messageSource.send(message) })

  /// The video's one player. A player that cannot be opened or that fails is reported once as
  /// "Couldn't be opened".
  @ObservationIgnored private lazy var playback = AttachmentPlaybackController(
    scope: self,
    openPlayer: { [openAttachmentPlayerUseCase, makeMediaPlayer] attachmentId, kind in
      makeMediaPlayer(
        try openAttachmentPlayerUseCase(
          OpenAttachmentPlayerParams(attachmentId: attachmentId, kind: kind)))
    },
    closePlayer: { [closeAttachmentPlayerUseCase] player in
      closeAttachmentPlayerUseCase(player.player)
    },
    onPlayback: { [weak self] playback in self?.publishPlayback(playback) },
    onFailure: { [weak self] in self?.messageSource.send(.attachmentStateUnopenable) },
    clock: clock)

  /// The page on screen; starts as the tapped item and follows the pager.
  @ObservationIgnored private var selectedId: String

  /// The videos started on their own already; from then on a start is the user's tap.
  @ObservationIgnored private var autoStarted: Set<String> = []
  @ObservationIgnored private var hasAppeared = false
  /// The pages as last published, for Kotlin's `distinctUntilChanged`; nil until the first.
  @ObservationIgnored private var publishedPages: ShownPages?

  /// The received view-once message this screen shows, or nil for any other item.
  @ObservationIgnored private var viewOnceMessageId: String?
  /// The answer of the one look: nil until asked and answered, then whether this screen may show
  /// the item.
  @ObservationIgnored private var viewOnceAllowed: Bool?
  @ObservationIgnored private var viewOnceAsked = false
  @ObservationIgnored private var latestPages: [AttachmentUi] = []

  /// What one value of the observation says: the pages, and the view-once message that holds them.
  private struct ShownPages: Equatable {
    var pages: [AttachmentUi]
    var viewOnceId: String?
    var message: ViewerMessage?
  }

  /// `makeMediaPlayer` drives the player `openAttachmentPlayerUseCase` opens,
  /// `AVAttachmentMediaPlayer` outside tests; `clock` times the playback's progress.
  public init(
    conversationId: String,
    attachmentId: String,
    origin: AttachmentViewerOrigin,
    getChatMessagesUseCase: GetChatMessagesUseCase,
    getConversationByIdUseCase: any UseCase<
      String, AsyncThrowingStream<Conversation?, any Error>
    >,
    downloadAttachmentUseCase: any UseCase<DownloadAttachmentParams, Bool>,
    exportAttachmentUseCase: any UseCase<ExportAttachmentRequest, ExportAttachmentResult>,
    openAttachmentPlayerUseCase: OpenAttachmentPlayerUseCase,
    closeAttachmentPlayerUseCase: CloseAttachmentPlayerUseCase,
    openViewOnceUseCase: any UseCase<String, Bool>,
    consumeViewOnceUseCase: any UseCase<String, Void>,
    deleteMessagesUseCase: DeleteMessagesUseCase,
    observeChatSetup: ObserveChatSetupUseCase,
    makeMediaPlayer: @escaping @MainActor (AVPlayer) -> any AttachmentMediaPlayer = {
      AVAttachmentMediaPlayer(player: $0)
    },
    clock: any Clock<Duration> = ContinuousClock(),
    chatRequests: ViewerChatRequests = ViewerChatRequests(),
    globalErrorHandler: (any ErrorHandler)? = nil
  ) {
    self.conversationId = conversationId
    self.attachmentId = attachmentId
    self.origin = origin
    self.selectedId = attachmentId
    self.getChatMessagesUseCase = getChatMessagesUseCase
    self.getConversationByIdUseCase = getConversationByIdUseCase
    self.downloadAttachmentUseCase = downloadAttachmentUseCase
    self.exportAttachmentUseCase = exportAttachmentUseCase
    self.openAttachmentPlayerUseCase = openAttachmentPlayerUseCase
    self.closeAttachmentPlayerUseCase = closeAttachmentPlayerUseCase
    self.openViewOnceUseCase = openViewOnceUseCase
    self.consumeViewOnceUseCase = consumeViewOnceUseCase
    self.deleteMessagesUseCase = deleteMessagesUseCase
    self.observeChatSetup = observeChatSetup
    self.makeMediaPlayer = makeMediaPlayer
    self.clock = clock
    self.chatRequests = chatRequests
    super.init(logCategory: .attachments, globalErrorHandler: globalErrorHandler)
  }

  /// What the viewer asks its host to do.
  public var events: AsyncStream<AttachmentViewerEvent> { eventSource.stream }

  /// One-shot notices, as string keys the screen resolves in the user's language.
  public var transientMessages: AsyncStream<L10nKey> { messageSource.stream }

  /// The screen has appeared: starts the viewer the first time, as Android's `init` does, and does
  /// nothing on later calls.
  public func onAppear() {
    guard !hasAppeared else { return }
    hasAppeared = true
    if conversationId.isEmpty || attachmentId.isEmpty {
      state.isLoading = false
    } else {
      observeItem()
      observeSetup()
    }
  }

  /// In a chat this linked device cannot write in yet the viewer offers nothing that tells the
  /// other side: no reply, no reaction, no delete for everyone.
  private func observeSetup() {
    launchWithErrorHandling { [self] in
      for await setup in observeChatSetup(conversationId) {
        try Task.checkCancellation()
        takesActions = setup == nil
        if let latest { receive(conversation: latest.conversation, holder: latest.holder) }
      }
    }
  }

  private func observeItem() {
    launchWithErrorHandling { [self] in
      do {
        let conversations = try await getConversationByIdUseCase(conversationId)
        // The message that holds the item, read by the item's id, so the item stays reachable
        // however old its message is: the chat only holds its newest messages
        let holders = getChatMessagesUseCase.holdingAttachment(
          conversationId: conversationId, attachmentId: attachmentId)
        try await collectCombined(conversations, holders) { [weak self] conversation, holder in
          self?.receive(conversation: conversation, holder: holder)
        }
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        // The type only: an error's description can carry what it was about
        log.warning("Could not observe the attachment: \(errorTypeName(error))")
        state.isLoading = false
      }
    }
  }

  /// One value of the combined observation: the pages found in `holder`, the message that holds
  /// the item, handed on when they changed. The page on screen stays the one the pager is on.
  ///
  /// A received view-once item is held back until this screen has the one look at it
  /// (`askForTheLook`), and it leaves no way out: no export.
  private func receive(conversation: Conversation?, holder: Message?) {
    latest = (conversation, holder)
    let ownDid = conversation?.participants.first { $0.isCurrentUser }?.userId
    let once =
      holder.map { $0.viewOnce && !isOwnMessage(senderId: $0.senderId, currentUserDid: ownDid) }
      ?? false
    // Nothing leaves a whistle thread, nor a conversation that has not answered, and no
    // view-once item ever leaves it, our own included
    let canExport =
      (conversation.map { $0.type != .whistle } ?? false) && !once && holder?.viewOnce != true
    let all = holder.flatMap { pagesUi(of: $0, ownDid: ownDid, canExport: canExport) } ?? []
    let onceId = once ? holder?.id : nil
    let message = holder.map { viewerMessage($0, conversation: conversation, ownDid: ownDid) }
    let value = ShownPages(pages: all, viewOnceId: onceId, message: message)
    if let publishedPages, publishedPages == value { return }
    publishedPages = value
    viewOnceMessageId = onceId
    latestPages = all
    if let onceId { askForTheLook(onceId, all) }
    let pages = shown(all)
    let index =
      pages.firstIndex { $0.id == selectedId } ?? pages.firstIndex { $0.id == attachmentId } ?? 0
    let item = pages.indices.contains(index) ? pages[index] : nil
    if let item { selectedId = item.id }
    state.item = item
    state.items = pages
    state.index = index
    state.viewOnce = onceId != nil
    state.message = message
    state.isLoading = onceId != nil && viewOnceAllowed == nil && all.contains(where: isViewable)
    if let item {
      startVideoIfReady(item)
    } else {
      playback.stop()
    }
  }

  private func viewerMessage(_ holder: Message, conversation: Conversation?, ownDid: String?)
    -> ViewerMessage
  {
    let isOwn = isOwnMessage(senderId: holder.senderId, currentUserDid: ownDid)
    let offered = conversation != nil && !holder.viewOnce
    // The conversation as the rules of what tells the other side read it
    let acting = takesActions ? conversation : nil
    return ViewerMessage(
      id: holder.id,
      sender: conversation?.nicknameOf(holder.senderId)
        ?? conversation?.participants.first { $0.userId == holder.senderId }
        .flatMap { $0.displayName.isEmpty ? nil : $0.displayName },
      isOwn: isOwn,
      sentAt: holder.timestamp,
      caption: holder.content.isEmpty ? nil : holder.content,
      details: Dictionary(
        holder.attachments.map {
          (
            $0.id,
            AttachmentDetails(
              size: $0.size, mediaType: $0.sniffedType ?? $0.mediaType, width: $0.width,
              height: $0.height)
          )
        }, uniquingKeysWith: { first, _ in first }),
      canReply: offered && acting.map(ForwardRules.acceptsForward) == true,
      canForward: offered
        && conversation.map(ForwardRules.canForwardFrom) == true
        && ForwardRules.canForward(holder),
      canDelete: conversation != nil,
      canReact: offered && ReactionRules.canReact(holder, in: acting),
      ownDid: ownDid,
      canDeleteForEveryone: DeleteRules.canDeleteForEveryone(
        [holder], in: acting, isOwn: { _ in isOwn }),
      isWhistle: conversation?.type == .whistle)
  }

  /// The item can be looked at now: a picture that is here, or a video that opens.
  private func isViewable(_ item: AttachmentUi) -> Bool {
    item.contentRef != nil || (item.kind == .video && item.actions.contains(.open))
  }

  /// A view-once item stays hidden until the one look has been granted to this screen.
  private func shown(_ pages: [AttachmentUi]) -> [AttachmentUi] {
    viewOnceMessageId != nil && viewOnceAllowed != true && pages.contains(where: isViewable)
      ? [] : pages
  }

  /// Takes the one look once an item can be seen. Asked before anything is drawn, so a second
  /// screen, or this one after a kill, is refused and shows nothing.
  private func askForTheLook(_ messageId: String, _ pages: [AttachmentUi]) {
    if viewOnceAsked || !pages.contains(where: isViewable) { return }
    viewOnceAsked = true
    launchWithErrorHandling { [self] in
      let granted: Bool
      do {
        granted = try await openViewOnceUseCase(messageId)
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        log.warning("Could not take the view-once look: \(errorTypeName(error))")
        granted = false
      }
      viewOnceAllowed = granted
      let pages = shown(latestPages)
      let index = pages.firstIndex { $0.id == selectedId } ?? 0
      let item = pages.indices.contains(index) ? pages[index] : nil
      state.item = item
      state.items = pages
      state.index = index
      state.isLoading = false
      if let item { startVideoIfReady(item) }
    }
  }

  /// Closes the look out: the item, its file and its picture are deleted. Called when the screen
  /// leaves, on a task of its own so the screen going away does not cancel it.
  private func consumeIfOpened() {
    guard let id = viewOnceMessageId, viewOnceAllowed == true else { return }
    viewOnceAllowed = false
    let consume = consumeViewOnceUseCase
    let log = log
    Task {
      do {
        try await consume(id)
      } catch {
        log.warning("Could not consume the view-once item: \(errorTypeName(error))")
      }
    }
  }

  /// The viewer left the foreground while it showed a view-once item, or the app locked: the look
  /// is over, so the item is deleted and the screen closes. A turn of the phone is not that.
  public func onStopped() {
    guard viewOnceMessageId != nil, viewOnceAllowed == true else { return }
    playback.stop()
    consumeIfOpened()
    navigateBack()
  }

  /// The pages of `message`, the one that holds `attachmentId`: its pictures and videos as its
  /// bubble draws them, in message order; nil when the item is not in this message. An item that
  /// is not one of those, which no route leads here with, is a page of its own.
  private func pagesUi(of message: Message, ownDid: String?, canExport: Bool) -> [AttachmentUi]? {
    guard message.attachments.contains(where: { $0.id == attachmentId }) else { return nil }
    let isOwn = isOwnMessage(senderId: message.senderId, currentUserDid: ownDid)
    let all = message.attachments.map {
      $0.toAttachmentUi(
        messageId: message.id, isOwn: isOwn, messageStatus: message.status, canExport: canExport)
    }
    let visual = all.filter(\.isVisual)
    return visual.contains { $0.id == attachmentId } ? visual : all.filter { $0.id == attachmentId }
  }

  /// Where the player stands, with the player itself for the surface: both come from the control,
  /// so a player it closed, after an error or the lock, leaves the state as well.
  private func publishPlayback(_ playbackUi: PlaybackUi?) {
    state.playback = playbackUi
    state.player = playback.player
  }

  /// A video that can be opened plays at once, once per screen. The player is kept across state
  /// changes of the item; one that failed or was released is not reopened by the item's next
  /// progress write, which would restart the video behind the user's back.
  private func startVideoIfReady(_ item: AttachmentUi) {
    if autoStarted.contains(item.id) || item.kind != .video || !item.actions.contains(.open) {
      return
    }
    autoStarted.insert(item.id)
    playback.toggle(attachmentId: item.id, kind: .video, durationMs: item.durationMs)
  }

  /// The pager settled on `index`: that page's item is the one on screen, so the player of the page
  /// left is closed, and a video that is here starts at once, as it does on arrival.
  public func onPageSelected(_ index: Int) {
    guard state.items.indices.contains(index) else { return }
    let target = state.items[index]
    if target.id == selectedId { return }
    selectedId = target.id
    playback.stop()
    autoStarted.remove(target.id)
    state.item = target
    state.index = index
    startVideoIfReady(target)
  }

  /// Play or pause the video, or open it again after it failed or the lock released it.
  public func onTogglePlayback() {
    guard let item = state.item, item.kind == .video else { return }
    playback.toggle(attachmentId: item.id, kind: .video, durationMs: item.durationMs)
  }

  /// The page the user acted on: `itemId` when the screen names it, since a tap during the settle
  /// of a swipe lands on the page that is coming in, not the one still marked as on screen.
  private func actedOn(_ itemId: String?) -> AttachmentUi? {
    itemId.flatMap { id in state.items.first { $0.id == id } } ?? state.item
  }

  /// Fetch an item that is not here yet, from the viewer's own Download control.
  public func onDownload(itemId: String? = nil) {
    guard let item = actedOn(itemId), item.actions.contains(.download) else { return }
    launchWithErrorHandling(showGlobalBanner: true) { [self] in
      if !(try await downloadAttachmentUseCase(DownloadAttachmentParams(attachmentId: item.id))) {
        log.debug("Attachment not handed to the download job")
      }
    }
  }

  /// The menu's Share: the item on screen goes to the system share sheet, through the export
  /// controller's copy and its clean-up.
  public func onShare(itemId: String? = nil) { export(itemId, .share) }

  /// The menu's Save: the item on screen goes to a document the user picks.
  public func onSave(itemId: String? = nil) { export(itemId, .save) }

  /// The overflow menu's "Open with…": the item on screen goes to another app the user picks.
  public func onOpenWith(itemId: String? = nil) { export(itemId, .openWith) }

  private func export(_ itemId: String?, _ action: ExportAction) {
    guard viewOnceMessageId == nil, let item = actedOn(itemId) else { return }
    state.sheet = nil
    attachmentExport.open(item, preselected: action)
  }

  public func onMenuClick() { showSheet(.menu) }

  /// The quick reactions' plus: the full emoji picker opens.
  public func onMoreReactionsClick() { showSheet(.reactions) }

  public func onInfoClick() { showSheet(.info) }

  public func onSheetDismissed() { state.sheet = nil }

  private func showSheet(_ sheet: ViewerSheet) {
    guard viewOnceMessageId == nil else { return }
    state.sheet = sheet
  }

  /// The chat takes over with the reply set to this message.
  public func onReplyClick() { handOverToChat(.reply) }

  public func onForwardClick() { showSheet(.forward) }

  public func onDeleteClick() { showSheet(.delete) }

  /// The chat opens scrolled to this message.
  public func onShowInChat() { handOverToChat(.show) }

  private func handOverToChat(_ action: ViewerChatAction) {
    guard viewOnceMessageId == nil, let messageId = state.message?.id else { return }
    state.sheet = nil
    playback.stop()
    consumeIfOpened()
    chatRequests.post(
      ViewerChatRequest(conversationId: conversationId, messageId: messageId, action: action))
    eventSource.send(.openChat(conversationId))
  }

  public func onAllMedia() {
    state.sheet = nil
    playback.stop()
    eventSource.send(.openConversationMedia(conversationId))
  }

  /// The forward picker has sent the message on.
  public func onForwarded() {
    state.sheet = nil
    messageSource.send(.forwardStarted)
  }

  public func onDeleteForMe() {
    delete { [self] ids in
      let result = try await deleteMessagesUseCase.forMe(
        conversationId: conversationId, messageIds: ids)
      let kept = result.kept > 0
      if kept { messageSource.send(.messageDeleteKept) }
      return !kept
    }
  }

  public func onDeleteForEveryone() {
    delete { [self] ids in
      let deleted = try await deleteMessagesUseCase.forEveryone(
        conversationId: conversationId, messageIds: ids)
      let refused = deleted == 0
      if refused { messageSource.send(.messageDeleteEveryoneRefused) }
      return !refused
    }
  }

  /// Runs `action` on this message; the viewer closes once the message is gone.
  private func delete(_ action: @escaping @MainActor ([String]) async throws -> Bool) {
    guard let messageId = state.message?.id else { return }
    state.sheet = nil
    launchWithErrorHandling { [self] in
      do {
        if try await action([messageId]) { navigateBack() }
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        log.error("Delete from the viewer failed: \(errorTypeName(error))")
        messageSource.send(.messageDeleteEveryoneRefused)
      }
    }
  }

  public func navigateBack() {
    eventSource.send(.navigateBack)
  }

  /// Closes the video's player with the screen.
  public override func onCleared() {
    super.onCleared()
    playback.stop()
    consumeIfOpened()
  }
}
