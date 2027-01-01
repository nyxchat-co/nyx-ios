import AVFoundation
import NyxDesignSystem
import NyxDomain
import NyxL10n
import NyxProtocol
import SwiftUI
import UIKit

/// One image or video of a chat, full screen (`docs/protocols/attachments.md`, "On the device"): a
/// zoomable image, or a video with play, pause and progress. A received item that is here has Share
/// and Save in the header's menu, as far as it offers them, next to Reply, Forward and Delete; the
/// header names the sender and the time, the caption sits above the quick reactions, and a tap
/// hides both.
/// nyx-android's `AttachmentViewerScreen`.
///
/// Android draws the video on a `SurfaceView` made secure, so a screenshot or a screen recording
/// shows black where the frames are. iOS has no secure layer: the app's privacy cover hides every
/// screen while the screen is recorded, mirrored or captured, and a screenshot cannot be refused.
/// A received view-once item adds its own guard (`ViewOnceCaptureGuard`): the screen is blank
/// while the scene is captured, it offers no export, and the look ends when the screen leaves the
/// foreground or the app locks.
///
/// The picture decodes through the environment's `attachmentImageLoader`, and an export starts
/// through its `attachmentExportLauncher`. The screen calls the view model's `onAppear()` as it
/// appears; its host clears the view model (`clear()`) when the screen leaves, which closes the
/// video's player. One-shot notices show as notices while the screen is active and the app
/// unlocked: the lock screen leaves this screen mounted beneath it.
public struct AttachmentViewerScreen: View {
  let viewModel: AttachmentViewerViewModel
  let isAppLocked: Bool
  let onEvent: (AttachmentViewerEvent) -> Void
  let forwardSheet: ViewerForwardSheet?
  let reactionBar: ViewerReactionBar?
  let reactionPicker: ViewerReactionPicker?

  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.inAppNotifier) private var notifier

  /// - Parameters:
  ///   - isAppLocked: whether the lock screen is up.
  ///   - onEvent: what the viewer asks its host to do.
  ///   - forwardSheet: the forward picker the host draws, the chat's own; without one the viewer
  ///     shows none.
  ///   - reactionBar: the chat's quick reactions the host draws under the item; without one the
  ///     viewer shows none.
  ///   - reactionPicker: the chat's full emoji picker, which the bar's plus opens.
  public init(
    viewModel: AttachmentViewerViewModel, isAppLocked: Bool,
    onEvent: @escaping (AttachmentViewerEvent) -> Void,
    forwardSheet: ViewerForwardSheet? = nil, reactionBar: ViewerReactionBar? = nil,
    reactionPicker: ViewerReactionPicker? = nil
  ) {
    self.viewModel = viewModel
    self.isAppLocked = isAppLocked
    self.onEvent = onEvent
    self.forwardSheet = forwardSheet
    self.reactionBar = reactionBar
    self.reactionPicker = reactionPicker
  }

  public var body: some View {
    let viewModel = viewModel
    ZStack {
      AttachmentViewerContent(
        state: viewModel.state,
        onBackClick: viewModel.navigateBack,
        onTogglePlayback: viewModel.onTogglePlayback,
        onDownloadClick: { viewModel.onDownload(itemId: $0) },
        onMenu: viewModel.onMenuClick,
        onMoreReactions: viewModel.onMoreReactionsClick,
        reactionBar: reactionBar,
        onPageSelected: viewModel.onPageSelected
      )
      .viewOnceCaptureGuard(viewOnce: viewModel.state.viewOnce)
      // The viewer is blurred behind the export confirmation and the sheets, as behind every
      // modal. A video's own surface is not part of the SwiftUI content, so it may not blur.
      .modalBlur(viewModel.attachmentExport.state.isModalVisible || viewModel.state.sheet != nil)

      AttachmentExportHost(export: viewModel.attachmentExport)

      ViewerSheets(
        viewModel: viewModel, forwardSheet: forwardSheet, reactionPicker: reactionPicker)
    }
    .toolbar(.hidden, for: .navigationBar)
    .accessibilityAction(.escape, viewModel.navigateBack)
    .onAppear { viewModel.onAppear() }
    // The look at a view-once item ends when the screen leaves the foreground or the app locks
    .onChange(of: scenePhase) { _, phase in
      if ViewOnceCaptureGuard.endsLook(phase) { viewModel.onStopped() }
    }
    .onChange(of: isAppLocked) { _, locked in
      if locked { viewModel.onStopped() }
    }
    .task {
      for await event in viewModel.events {
        onEvent(event)
      }
    }
    // Android collects them while RESUMED
    .task(id: scenePhase == .active && !isAppLocked) {
      guard scenePhase == .active, !isAppLocked else { return }
      for await message in viewModel.transientMessages {
        notifier?.show(message)
      }
    }
  }
}

/// The forward picker of the chat the viewer was opened from, for `messageId` of `conversationId`:
/// the host draws it, since the viewer sees no sibling feature.
public typealias ViewerForwardSheet =
  @MainActor (
    _ conversationId: String, _ messageId: String, _ onDismiss: @escaping () -> Void,
    _ onForwarded: @escaping () -> Void
  ) -> AnyView

/// The chat's quick reactions for `messageId`, held by the account `ownDid` in its conversation;
/// `onMore` opens the full picker.
public typealias ViewerReactionBar =
  @MainActor (_ messageId: String, _ ownDid: String?, _ onMore: @escaping () -> Void) -> AnyView

/// The chat's full emoji picker for `messageId`, which closes through `onDismiss`.
public typealias ViewerReactionPicker =
  @MainActor (_ messageId: String, _ ownDid: String?, _ onDismiss: @escaping () -> Void) -> AnyView

/// What the header's menu offers of the message and the item on screen above its other rows, and
/// Delete below them: each only where the message allows it. Share and Save go together, as far as
/// the item offers an export.
struct ViewerMenuActions: Equatable {
  let reply: Bool
  let forward: Bool
  let export: Bool
  let delete: Bool

  init(message: ViewerMessage, item: AttachmentUi?) {
    reply = message.canReply
    forward = message.canForward
    export = item?.actions.contains(.export) == true
    delete = message.canDelete
  }
}

/// The viewer's content for `state`, without the view model: nyx-android's
/// `AttachmentViewerContent`.
struct AttachmentViewerContent: View {
  let state: AttachmentViewerUiState
  let onBackClick: () -> Void
  let onTogglePlayback: () -> Void
  let onDownloadClick: (String) -> Void
  var onMenu: () -> Void = {}
  var onMoreReactions: () -> Void = {}
  var reactionBar: ViewerReactionBar?
  var onPageSelected: (Int) -> Void = { _ in }

  /// The page the pager is on, which leads the settled one while a swipe runs: the title names
  /// what the user sees. Nil until the pager moves,
  /// when it is the item on screen.
  @State private var pagerId: String?
  @State private var chromeVisible = true
  @Environment(\.nyxTheme) private var theme

  var body: some View {
    let shownId = Binding(get: { pagerId ?? state.item?.id }, set: { pagerId = $0 })
    let shown = state.items.first { $0.id == shownId.wrappedValue } ?? state.item
    let header = ViewerHeaderModel(state: state, shown: shown)
    VStack(spacing: 0) {
      if chromeVisible {
        ViewerHeader(
          model: header, onBackClick: onBackClick,
          onMoreClick: state.message != nil && !state.viewOnce ? onMenu : nil
        )
        .transition(.opacity)
      }

      ZStack {
        content(shownId: shownId)
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)

      if chromeVisible, let message = state.message, !state.viewOnce {
        VStack(spacing: 0) {
          if let caption = message.caption {
            Text(caption)
              .nyxTextStyle(NyxTypography.bodyMedium)
              .foregroundStyle(theme.colorScheme.onBackground.color)
              .lineLimit(4)
              .truncationMode(.tail)
              .frame(maxWidth: .infinity, alignment: .leading)
              .padding(.horizontal, NyxDimensions.contentPaddingHorizontal)
              .padding(.vertical, NyxDimensions.spacingSmall)
          }
          if message.canReact, let reactionBar {
            reactionBar(message.id, message.ownDid, onMoreReactions)
          }
        }
        .transition(.opacity)
      }
    }
    .animation(.easeInOut(duration: 0.2), value: chromeVisible)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(theme.colorScheme.background.color.ignoresSafeArea())
  }

  @ViewBuilder
  private func content(shownId: Binding<String?>) -> some View {
    switch ViewerBody(state) {
    case .loading:
      ProgressView()
        .progressViewStyle(.circular)
        .controlSize(.large)
        .tint(theme.colorScheme.onBackground.copy(alpha: WhistleDefaults.progressAlpha).color)
    case .pager:
      ViewerPager(
        state: state, shownId: shownId, onPageSelected: onPageSelected,
        onTogglePlayback: onTogglePlayback, onDownloadClick: onDownloadClick,
        onTap: { chromeVisible.toggle() }, onClose: onBackClick)
    case .unopenable:
      StatusMessage(text: L10n.string(.attachmentStateUnopenable))
    }
  }
}

/// What the viewer's body shows: the spinner while the conversation has not answered, the pager
/// over the message's pictures and videos, and "Couldn't be opened" for an item that is gone.
enum ViewerBody: Equatable {
  case loading
  case pager
  case unopenable

  init(_ state: AttachmentViewerUiState) {
    if state.isLoading {
      self = .loading
    } else if state.item == nil {
      self = .unopenable
    } else {
      self = .pager
    }
  }
}

/// What one page of the pager shows: the image, the video that is on screen, the poster of a video
/// that is not yet, or "Couldn't be opened" for a voice note, which plays in its bubble, or a file,
/// which never opens here.
enum ViewerPage: Equatable {
  case image(AttachmentUi)
  case video(AttachmentUi)
  case poster(AttachmentUi)
  case unopenable

  /// `item`'s page, `currentId` being the item on screen: only that page owns the player.
  init(_ item: AttachmentUi, currentId: String?) {
    switch item.kind {
    case .image: self = .image(item)
    case .video: self = item.id == currentId ? .video(item) : .poster(item)
    case .voice, .file: self = .unopenable
    }
  }
}

/// What the header says and offers for the page `shown`: nyx-android's `ViewerHeader` arguments.
struct ViewerHeaderModel: Equatable {
  /// The sender, "You" for our own; "Photo" or "Video" while the message is not known; nothing
  /// while the item loads or once it is gone.
  let title: String
  /// When the message was sent or received, and "2 / 6" where it has several pages.
  let subtitle: String?
  /// What VoiceOver reads for the subtitle: "2 / 6" would be read as "2 slash 6", so it hears
  /// the cell's own label, "Photo 2 of 6".
  let subtitleLabel: String?

  init(state: AttachmentViewerUiState, shown: AttachmentUi?) {
    let position =
      shown.flatMap { item in state.items.firstIndex { $0.id == item.id } }
      ?? state.index
    let count = state.items.count
    let message = state.message
    // The view-once look says what it is in place of the item's name
    if state.viewOnce {
      title = L10n.string(.attachmentViewerViewOnce)
      subtitle = nil
      subtitleLabel = nil
    } else {
      title =
        message.flatMap { $0.isOwn ? L10n.string(.chatReplyToYou) : $0.sender }
        ?? shown.map(viewerTitle) ?? ""
      let counter =
        count > 1 && shown != nil
        ? L10n.string(.attachmentViewerCounter, Int64(position + 1), Int64(count)) : nil
      let cellLabel =
        count > 1 && shown != nil
        ? L10n.string(
          shown?.kind == .video ? .attachmentAlbumCellVideo : .attachmentAlbumCellPhoto,
          Int64(position + 1), Int64(count)) : nil
      let moment = message.map { formatMoment($0.sentAt) }
      let parts = [moment, counter].compactMap { $0 }
      let spoken = [moment, cellLabel].compactMap { $0 }
      subtitle = parts.isEmpty ? nil : parts.joined(separator: " · ")
      subtitleLabel = spoken.isEmpty ? nil : spoken.joined(separator: " · ")
    }
  }
}

/// A moment as `locale` writes a date and a time.
func formatMoment(_ millis: Int64, locale: Locale = L10n.locale) -> String {
  Date(timeIntervalSince1970: TimeInterval(millis) / 1000)
    .formatted(
      Date.FormatStyle(
        date: .abbreviated, time: .shortened, locale: locale, calendar: locale.calendar))
}

/// The items of the message side by side, swiped through (`docs/protocols/attachments.md`, "On the
/// device"). The page the swipe settles on becomes the item on screen, which the top bar's menu,
/// the download and the player follow. Only that page owns the player; the others show their
/// picture, or a video's poster, until they are reached. A picture that is zoomed in keeps its drag
/// for panning, as Android's `transformable(canPan = { scale > 1f })` does, so the pager does not
/// scroll then.
private struct ViewerPager: View {
  let state: AttachmentViewerUiState
  @Binding var shownId: String?
  let onPageSelected: (Int) -> Void
  let onTogglePlayback: () -> Void
  let onDownloadClick: (String) -> Void
  let onTap: () -> Void
  let onClose: () -> Void

  /// How far down, in points, a drag closes the viewer.
  private static let closeDrag: CGFloat = 120

  /// Whether the picture on screen is zoomed in, as its page reports.
  @State private var isZoomed = false

  var body: some View {
    ScrollView(.horizontal) {
      LazyHStack(spacing: 0) {
        ForEach(state.items) { item in
          ViewerPageView(
            page: ViewerPage(item, currentId: state.item?.id), state: state,
            onTogglePlayback: onTogglePlayback, onTap: onTap,
            onDownloadClick: { onDownloadClick(item.id) }
          )
          .containerRelativeFrame(.horizontal)
          .frame(maxHeight: .infinity)
        }
      }
      .scrollTargetLayout()
    }
    .scrollIndicators(.hidden)
    .scrollTargetBehavior(.paging)
    .scrollPosition(id: $shownId)
    .scrollDisabled(isZoomed)
    .onPreferenceChange(ImageZoomedKey.self) { isZoomed = $0 }
    // A pull down on the picture at rest closes the viewer; a zoomed picture takes the drag
    .simultaneousGesture(
      DragGesture(minimumDistance: 24).onEnded { value in
        let down = value.translation.height
        if !isZoomed, down > Self.closeDrag, down > abs(value.translation.width) * 2 { onClose() }
      }
    )
    // The page the swipe reaches is the item on screen. Android waits for the pager to settle;
    // iOS 17 has no scroll-phase callback, so the page takes over as the scroll position moves
    // onto it, which a paging scroll does as it snaps.
    .onChange(of: shownId) { _, id in
      guard let index = state.items.firstIndex(where: { $0.id == id }) else { return }
      onPageSelected(index)
    }
    // The item on screen can move without a swipe, when the one it stood on drops out of the list
    .onChange(of: state.item?.id) { _, id in shownId = id }
  }
}

/// One page of the pager, by what it shows.
private struct ViewerPageView: View {
  let page: ViewerPage
  let state: AttachmentViewerUiState
  let onTogglePlayback: () -> Void
  let onTap: () -> Void
  let onDownloadClick: () -> Void

  var body: some View {
    switch page {
    case .image(let item):
      ImageViewer(item: item, onTap: onTap, onDownloadClick: onDownloadClick)
    case .video(let item):
      VideoViewer(
        item: item, player: state.player, playback: state.playback,
        onTogglePlayback: onTogglePlayback, onDownloadClick: onDownloadClick
      )
      .tapsToggleChrome(onTap)
    case .poster(let item):
      VideoPoster(item: item)
        .tapsToggleChrome(onTap)
    case .unopenable:
      StatusMessage(text: L10n.string(.attachmentStateUnopenable))
        .tapsToggleChrome(onTap)
    }
  }
}

extension View {
  /// A tap on the page, outside its own controls, shows or hides the bars.
  fileprivate func tapsToggleChrome(_ onTap: @escaping () -> Void) -> some View {
    frame(maxWidth: .infinity, maxHeight: .infinity)
      .contentShape(Rectangle())
      .onTapGesture(perform: onTap)
  }
}

/// A video that is not on screen yet: its poster, when it has one, so a swipe shows what is
/// coming.
private struct VideoPoster: View {
  let item: AttachmentUi

  var body: some View {
    if let ref = item.previewRef {
      AttachmentImage(
        ref: ref, label: L10n.string(.attachmentContentDescVideo), contentMode: .fit)
    }
  }
}

/// "Photo" or "Video"; a file would show its name, were one ever routed here.
func viewerTitle(_ item: AttachmentUi) -> String {
  switch item.kind {
  case .image: L10n.string(.attachmentPreviewPhoto)
  case .video: L10n.string(.attachmentPreviewVideo)
  case .voice: L10n.string(.attachmentPreviewVoice)
  case .file: item.name ?? L10n.string(.attachmentPreviewFile)
  }
}

/// Back plus the title, as the organisation detail and the member picker draw theirs, and at the
/// end the "More options" control of the chat header when `onMoreClick` is given.
private struct ViewerHeader: View {
  let model: ViewerHeaderModel
  let onBackClick: () -> Void
  let onMoreClick: (() -> Void)?

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    HStack(spacing: NyxDimensions.spacingSmall) {
      NyxIconButton(size: NyxDimensions.minTouchTarget, action: onBackClick) {
        NyxIconView(
          icon: .chevronLeft, size: NyxDimensions.iconSizeMedium,
          label: L10n.string(.contentDescBack)
        )
        .foregroundStyle(theme.colorScheme.onBackground)
      }

      VStack(alignment: .leading, spacing: 0) {
        Text(model.title)
          .nyxTextStyle(NyxTypography.titleMedium)
          .foregroundStyle(theme.colorScheme.onBackground)
          .lineLimit(1)
          .truncationMode(.tail)
          .accessibilityAddTraits(.isHeader)
        if let subtitle = model.subtitle {
          Text(subtitle)
            .nyxTextStyle(NyxTypography.bodySmall)
            .foregroundStyle(
              theme.colorScheme.onBackground.copy(alpha: WhistleDefaults.supportingAlpha)
            )
            .lineLimit(1)
            .truncationMode(.tail)
            .accessibilityLabel(model.subtitleLabel ?? subtitle)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)

      if let onMoreClick {
        NyxIconButton(size: NyxDimensions.minTouchTarget, action: onMoreClick) {
          NyxIconView(
            icon: .dotsVertical, size: NyxDimensions.iconSizeMedium,
            label: L10n.string(.chatMoreOptions)
          )
          .foregroundStyle(theme.colorScheme.onBackground)
        }
      }
    }
    .frame(maxWidth: .infinity)
    .padding(NyxDimensions.spacingSmall)
  }
}

/// How far an image is zoomed and moved: Compose's `rememberTransformableState` over the image's
/// `graphicsLayer`. It zooms from 1 up to `maxZoom` and moves only while zoomed in; at 1 it stays
/// centred.
struct ImageZoom: Equatable {
  /// How far an image zooms in: `MAX_ZOOM`.
  static let maxZoom: CGFloat = 4

  var scale: CGFloat = 1
  var offset: CGSize = .zero

  /// Whether a drag moves the picture: only once it is zoomed in. At rest a drag is the pager's
  /// swipe.
  var canPan: Bool { scale > 1 }

  /// A pinch by `zoomChange` and a move by `panChange` since the last change of the gesture.
  mutating func apply(zoomChange: CGFloat, panChange: CGSize) {
    scale = min(max(scale * zoomChange, 1), Self.maxZoom)
    offset =
      scale > 1
      ? CGSize(width: offset.width + panChange.width, height: offset.height + panChange.height)
      : .zero
  }

  /// A double tap zooms an image at rest in, and puts a zoomed one back.
  mutating func toggle() {
    self = canPan ? ImageZoom() : ImageZoom(scale: Self.doubleTapZoom)
  }

  mutating func reset() {
    self = ImageZoom()
  }

  /// Where a double tap on an image at rest zooms to.
  static let doubleTapZoom: CGFloat = 2
}

/// Whether a picture below is zoomed in, which the pager reads to stand still.
struct ImageZoomedKey: PreferenceKey {
  static let defaultValue = false

  static func reduce(value: inout Bool, nextValue: () -> Bool) {
    value = value || nextValue()
  }
}

/// The image, decoded to the screen, pinch-zoomable up to `ImageZoom.maxZoom` and movable while
/// zoomed; a double tap zooms in, or puts it back when it is zoomed. Until the content is here, the state line and, for a remote
/// item, the Download control.
private struct ImageViewer: View {
  let item: AttachmentUi
  let onTap: () -> Void
  let onDownloadClick: () -> Void

  var body: some View {
    if let ref = item.contentRef {
      // A new picture starts unzoomed and with no failure
      ZoomableImage(ref: ref, animated: item.animated, claimedKind: item.claimedKind, onTap: onTap)
        .id(ref)
    } else {
      PendingContent(item: item, onDownloadClick: onDownloadClick)
    }
  }
}

/// The picture of `ref`, fitted to the screen, with its zoom; the reason in its place once it did
/// not decode.
private struct ZoomableImage: View {
  let ref: AttachmentImageRef
  let animated: Bool
  let claimedKind: AttachmentKind
  let onTap: () -> Void

  @Environment(\.nyxTheme) private var theme
  @State private var zoom = ImageZoom()
  @State private var failure: AttachmentStatus?
  /// The pinch's magnification and the drag's translation as last applied, within the gesture.
  @State private var lastMagnification: CGFloat = 1
  @State private var lastTranslation: CGSize = .zero

  var body: some View {
    if let failure {
      StatusMessage(text: L10n.string(attachmentStatusText(failure, kind: claimedKind)))
    } else {
      AttachmentPicture(
        ref: ref, animated: animated, label: L10n.string(.attachmentContentDescPhoto),
        contentMode: .fit, onBubble: theme.colorScheme.onBackground,
        onError: { failure = imageFailure($0) }
      )
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .scaleEffect(zoom.scale)
      .offset(zoom.offset)
      .contentShape(Rectangle())
      .gesture(
        MagnifyGesture()
          .onChanged { value in
            zoom.apply(
              zoomChange: value.magnification / lastMagnification, panChange: .zero)
            lastMagnification = value.magnification
          }
          .onEnded { _ in lastMagnification = 1 }
      )
      // A drag at rest is the pager's swipe; it moves the picture only once it is zoomed in
      .simultaneousGesture(
        DragGesture()
          .onChanged { value in
            let change = CGSize(
              width: value.translation.width - lastTranslation.width,
              height: value.translation.height - lastTranslation.height)
            zoom.apply(zoomChange: 1, panChange: change)
            lastTranslation = value.translation
          }
          .onEnded { _ in lastTranslation = .zero },
        including: zoom.canPan ? .all : .subviews
      )
      .onTapGesture(count: 2) { zoom.toggle() }
      .onTapGesture(perform: onTap)
      .preference(key: ImageZoomedKey.self, value: zoom.canPan)
      // A page that leaves the screen comes back unzoomed, and no longer holds the pager still
      .onDisappear {
        zoom.reset()
        lastMagnification = 1
        lastTranslation = .zero
      }
    }
  }
}

/// The video with play, pause, the position and the download's progress while the file is still
/// growing under it.
private struct VideoViewer: View {
  let item: AttachmentUi
  let player: (any AttachmentMediaPlayer)?
  let playback: PlaybackUi?
  let onTogglePlayback: () -> Void
  let onDownloadClick: () -> Void

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    if let player {
      let isPlaying = playback?.isPlaying == true
      VStack(spacing: NyxDimensions.spacingMedium) {
        VideoSurface(player: player.player)
          .aspectRatio(
            CGFloat(item.aspectRatio ?? AttachmentBubbleDefaults.defaultAspectRatio),
            contentMode: .fit
          )
          .frame(maxWidth: .infinity)

        HStack(spacing: NyxDimensions.spacingSmall) {
          NyxIconButton(size: NyxDimensions.minTouchTarget, action: onTogglePlayback) {
            NyxIconView(
              icon: isPlaying ? .playerPauseFilled : .playerPlayFilled,
              size: NyxDimensions.iconSizeMedium,
              label: L10n.string(isPlaying ? .attachmentActionPause : .attachmentActionPlay)
            )
            .foregroundStyle(theme.colorScheme.onBackground)
          }

          LinearProgress(
            progress: playback?.progress ?? 0, color: theme.colorScheme.onBackground,
            trackColor: theme.colorScheme.onBackground.copy(
              alpha: AttachmentBubbleDefaults.trackAlpha)
          )
          .frame(maxWidth: .infinity)

          Text(playbackTime(playback: playback, itemDurationMs: item.durationMs))
            .nyxTextStyle(NyxTypography.bodySmall)
            .foregroundStyle(
              theme.colorScheme.onBackground.copy(alpha: WhistleDefaults.supportingAlpha))
        }
        .padding(.horizontal, NyxDimensions.paddingMedium)

        if let status = item.status {
          Text(L10n.string(attachmentStatusText(status, kind: item.claimedKind)))
            .nyxTextStyle(NyxTypography.bodySmall)
            .foregroundStyle(
              theme.colorScheme.onBackground.copy(alpha: WhistleDefaults.supportingAlpha))
        }
      }
      .frame(maxWidth: .infinity)
    } else {
      PendingContent(item: item, onDownloadClick: onDownloadClick)
    }
  }
}

/// "position / length": the player's length once it knows one, the item's own until then.
func playbackTime(playback: PlaybackUi?, itemDurationMs: Int64?) -> String {
  let durationMs = playback.map(\.durationMs).flatMap { $0 > 0 ? $0 : nil } ?? itemDurationMs ?? 0
  return L10n.string(
    .attachmentPlaybackTime, formatPlaybackTime(playback?.positionMs ?? 0),
    formatPlaybackTime(durationMs))
}

/// The surface the video draws on: an `AVPlayerLayer`. The player is attached while the view is on
/// screen and detached when it leaves, so the frames never land anywhere else. Decorative to
/// VoiceOver, as Android's `SurfaceView` is: the controls under it say where the video stands.
private struct VideoSurface: UIViewRepresentable {
  let player: AVPlayer

  func makeUIView(context: Context) -> PlayerView {
    let view = PlayerView()
    // A SurfaceView is black until the first frame
    view.backgroundColor = .black
    view.playerLayer?.videoGravity = .resizeAspect
    view.isAccessibilityElement = false
    return view
  }

  func updateUIView(_ view: PlayerView, context: Context) {
    if view.playerLayer?.player !== player { view.playerLayer?.player = player }
  }

  static func dismantleUIView(_ view: PlayerView, coordinator: ()) {
    view.playerLayer?.player = nil
  }

  /// A view whose layer is the player's.
  final class PlayerView: UIView {
    override class var layerClass: AnyClass { AVPlayerLayer.self }

    /// The view's layer, which is of `layerClass`.
    var playerLayer: AVPlayerLayer? { layer as? AVPlayerLayer }
  }
}

/// Where an item that is not viewable yet stands: the ring while it moves, the Download control
/// while it waits, the state line otherwise.
private struct PendingContent: View {
  let item: AttachmentUi
  let onDownloadClick: () -> Void

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    VStack(spacing: NyxDimensions.spacingMedium) {
      if let progress = item.progress {
        CircularProgress(
          progress: progress, color: theme.colorScheme.onBackground,
          trackColor: theme.colorScheme.onBackground.copy(
            alpha: AttachmentBubbleDefaults.trackAlpha))
      } else if item.actions.contains(.download) {
        NyxIconButton(size: NyxDimensions.minTouchTarget, action: onDownloadClick) {
          NyxIconView(
            icon: .download, size: NyxDimensions.attachmentOverlayIconSize,
            label: L10n.string(.attachmentActionDownload)
          )
          .foregroundStyle(theme.colorScheme.onBackground)
        }
      }
      if let status = item.status {
        StatusMessage(text: L10n.string(attachmentStatusText(status, kind: item.claimedKind)))
      }
    }
  }
}

/// A line that says why there is nothing to show.
private struct StatusMessage: View {
  let text: String

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    Text(text)
      .nyxTextStyle(NyxTypography.bodyLarge)
      .foregroundStyle(theme.colorScheme.onBackground.copy(alpha: WhistleDefaults.secondaryAlpha))
      .multilineTextAlignment(.center)
      .padding(.horizontal, NyxDimensions.contentPaddingHorizontal)
  }
}

/// Material 3's determinate `CircularProgressIndicator`: a 40 pt ring, 4 pt wide with round ends,
/// the track behind it shown only past a gap on each side of the indicator. VoiceOver hears the
/// share done, as TalkBack reads its range.
private struct CircularProgress: View {
  /// `CircularIndicatorDiameter`.
  static let size: CGFloat = .ui(40)
  /// `ProgressIndicatorDefaults.CircularStrokeWidth`.
  static let strokeWidth: CGFloat = 4
  /// `ProgressIndicatorDefaults.CircularIndicatorTrackGapSize`.
  static let gap: CGFloat = .ui(4)

  let progress: Float
  let color: NyxColor
  let trackColor: NyxColor

  var body: some View {
    let done = CGFloat(min(max(progress, 0), 1))
    let circumference = CGFloat.pi * (Self.size - Self.strokeWidth)
    // The gap between the ends, the round caps included, as a share of the circle; none at 0
    let gap = min(done, (Self.gap + Self.strokeWidth) / circumference)
    let style = StrokeStyle(lineWidth: Self.strokeWidth, lineCap: .round)
    ZStack {
      if done + 2 * gap < 1 {
        Circle()
          .trim(from: done + gap, to: 1 - gap)
          .stroke(trackColor.color, style: style)
      }
      if done > 0 {
        Circle()
          .trim(from: 0, to: done)
          .stroke(color.color, style: style)
      }
    }
    .rotationEffect(.degrees(-90))
    .padding(Self.strokeWidth / 2)
    .frame(width: Self.size, height: Self.size)
    .accessibilityElement()
    .accessibilityValue(Text(progress, format: .percent.precision(.fractionLength(0))))
  }
}

/// Material 3's determinate `LinearProgressIndicator`: a 4 pt bar with round ends, the track past a
/// gap after the indicator, and the stop dot at the track's end. Drawn from the leading edge, so it
/// fills from the right in a right-to-left layout. VoiceOver hears the share done.
private struct LinearProgress: View {
  /// `LinearIndicatorHeight`.
  static let height: CGFloat = .ui(4)
  /// `ProgressIndicatorDefaults.LinearIndicatorTrackGapSize`.
  static let gap: CGFloat = .ui(4)

  let progress: Float
  let color: NyxColor
  let trackColor: NyxColor

  var body: some View {
    let done = CGFloat(min(max(progress, 0), 1))
    GeometryReader { proxy in
      let width = proxy.size.width
      let indicator = done * width
      let track = width - indicator - (done > 0 ? Self.gap : 0)
      // In a row, so the bar fills from the trailing side in a right-to-left layout
      HStack(spacing: 0) {
        if done > 0 {
          Capsule()
            .fill(color.color)
            .frame(width: max(indicator, Self.height))
        }
        if track > 0 {
          if done > 0 {
            Color.clear.frame(width: Self.gap)
          }
          Capsule()
            .fill(trackColor.color)
            .frame(width: track)
        }
      }
      .frame(width: width, alignment: .leading)
      // The stop indicator at the track's end
      .overlay(alignment: .trailing) {
        Circle()
          .fill(color.color)
          .frame(width: Self.height, height: Self.height)
      }
    }
    .frame(height: Self.height)
    .accessibilityElement()
    .accessibilityValue(Text(progress, format: .percent.precision(.fractionLength(0))))
  }
}

/// The sheets over the viewer: the overflow menu, Info, the reaction picker, the delete choice and
/// the forward picker.
private struct ViewerSheets: View {
  let viewModel: AttachmentViewerViewModel
  let forwardSheet: ViewerForwardSheet?
  let reactionPicker: ViewerReactionPicker?

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    if let message = viewModel.state.message {
      switch viewModel.state.sheet {
      case .menu:
        BottomSheetModal(
          title: L10n.string(.chatMoreOptions), onDismiss: viewModel.onSheetDismissed
        ) {
          let actions = ViewerMenuActions(message: message, item: viewModel.state.item)
          VStack(spacing: 0) {
            if actions.reply {
              ChatMenuItem(
                label: L10n.string(.chatReplyAction), icon: .arrowBackUp,
                action: viewModel.onReplyClick)
            }
            if actions.forward {
              ChatMenuItem(
                label: L10n.string(.messageActionForward), icon: .send,
                action: viewModel.onForwardClick)
            }
            if actions.export {
              ChatMenuItem(
                label: L10n.string(.attachmentViewerShare), icon: .share,
                action: { viewModel.onShare() })
              ChatMenuItem(
                label: L10n.string(.attachmentViewerSave), icon: .download,
                action: { viewModel.onSave() })
            }
            // The export policy offers "Open with" for a video or a file, never for a picture
            if let item = viewModel.state.item, item.actions.contains(.export),
              item.kind == .video || item.kind == .file
            {
              ChatMenuItem(
                label: L10n.string(.attachmentExportOpenWith), icon: .externalLink,
                action: { viewModel.onOpenWith(itemId: item.id) })
            }
            if viewModel.origin.offersShowInChat {
              ChatMenuItem(
                label: L10n.string(.attachmentViewerShowInChat), icon: .messageCircle,
                action: viewModel.onShowInChat)
            }
            ChatMenuItem(
              label: L10n.string(.chatMenuActionMedia), icon: .photo,
              action: viewModel.onAllMedia)
            ChatMenuItem(
              label: L10n.string(.attachmentViewerInfo), icon: .infoCircle,
              action: viewModel.onInfoClick)
            if actions.delete {
              ChatMenuItem(
                label: L10n.string(.chatMenuActionDelete), icon: .trash,
                action: viewModel.onDeleteClick)
            }
          }
          .padding(.horizontal, NyxDimensions.paddingSmall)
        }
      case .info:
        BottomSheetModal(
          title: L10n.string(.attachmentViewerInfo), onDismiss: viewModel.onSheetDismissed
        ) {
          let details = viewModel.state.item.flatMap { message.details[$0.id] }
          VStack(spacing: NyxDimensions.spacingSmall) {
            infoRow(
              L10n.string(message.isOwn ? .attachmentInfoSent : .attachmentInfoReceived),
              formatMoment(message.sentAt))
            if let details {
              infoRow(L10n.string(.attachmentInfoType), details.mediaType)
              infoRow(
                L10n.string(.attachmentInfoSize),
                formatShortFileSize(details.size))
              if let width = details.width, let height = details.height {
                infoRow(L10n.string(.attachmentInfoDimensions), "\(width) × \(height)")
              }
            }
          }
          .padding(.horizontal, NyxDimensions.contentPaddingHorizontal)
        }
      case .reactions:
        if message.canReact, let reactionPicker {
          reactionPicker(message.id, message.ownDid, viewModel.onSheetDismissed)
        }
      case .forward:
        if let forwardSheet {
          forwardSheet(
            viewModel.conversationId, message.id, viewModel.onSheetDismissed, viewModel.onForwarded)
        }
      case .delete:
        DeleteMessagesSheet(
          count: 1, canDeleteForEveryone: message.canDeleteForEveryone,
          isWhistle: message.isWhistle, onDeleteForMe: viewModel.onDeleteForMe,
          onDeleteForEveryone: viewModel.onDeleteForEveryone,
          onDismiss: viewModel.onSheetDismissed)
      case nil:
        EmptyView()
      }
    }
  }

  private func infoRow(_ label: String, _ value: String) -> some View {
    HStack {
      Text(label)
        .nyxTextStyle(NyxTypography.bodyMedium)
        .foregroundStyle(theme.colors.contentSecondary)
      Spacer()
      Text(value)
        .nyxTextStyle(NyxTypography.bodyMedium)
        .foregroundStyle(theme.colors.content)
        .multilineTextAlignment(.trailing)
    }
  }
}
