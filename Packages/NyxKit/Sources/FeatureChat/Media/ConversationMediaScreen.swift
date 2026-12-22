import NyxDesignSystem
import NyxDomain
import NyxL10n
import NyxProtocol
import SwiftUI

/// A conversation's "Media, links and files" screen, from its chat menu: Media is a grid of
/// thumbnails, Links the web links found in the text, Files the other attachments with name, size
/// and date, each newest first. A tap goes where it goes in the chat (`ConversationMediaViewModel`).
///
/// The export menu and the confirmation of a link blur the screen behind them, as the viewer's do.
/// One-shot notices show as notices while the screen is active and the app unlocked: the lock screen
/// leaves this screen mounted beneath it.
public struct ConversationMediaScreen: View {
  let viewModel: ConversationMediaViewModel
  let isAppLocked: Bool
  let onEvent: (ConversationMediaEvent) -> Void
  /// Whether all chats go through Tor, the current value first; nil in a build with no route.
  private let observeTorForAll: (@Sendable () -> AsyncStream<Bool>)?
  /// Links ask first over Tor, and until the route answers.
  @State private var torForAll: Bool

  /// The link a whistle thread asks about before it opens, while the question is up.
  @State private var linkToConfirm: String?
  /// Counts the links copied, for the haptic that goes with each.
  @State private var linkCopies = 0
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.openURL) private var openURL
  @Environment(\.inAppNotifier) private var notifier

  /// - Parameters:
  ///   - isAppLocked: whether the lock screen is up.
  ///   - onEvent: what the screen asks its host to do.
  public init(
    viewModel: ConversationMediaViewModel, isAppLocked: Bool,
    observeTorForAll: (@Sendable () -> AsyncStream<Bool>)? = nil,
    onEvent: @escaping (ConversationMediaEvent) -> Void
  ) {
    self.observeTorForAll = observeTorForAll
    _torForAll = State(initialValue: observeTorForAll != nil)
    self.viewModel = viewModel
    self.isAppLocked = isAppLocked
    self.onEvent = onEvent
  }

  public var body: some View {
    let viewModel = viewModel
    let state = viewModel.state
    let blurred = viewModel.attachmentExport.state.isModalVisible || linkToConfirm != nil
    ZStack {
      ConversationMediaContent(
        state: state,
        onBack: viewModel.onBack,
        onTabSelected: viewModel.onTabSelected,
        onAttachmentAction: viewModel.onAttachmentAction,
        onFileClick: viewModel.onFileClicked,
        onLinkClick: openLink,
        onLinkLongClick: copyLink,
        onLoadMore: viewModel.onLoadMore
      )
      .modalBlur(blurred)

      AttachmentExportHost(export: viewModel.attachmentExport)

      if let url = linkToConfirm {
        LinkConfirmModal(
          url: url,
          onConfirm: {
            linkToConfirm = nil
            openExternally(url)
          },
          onDismiss: { linkToConfirm = nil })
      }
    }
    .sensoryFeedback(.impact, trigger: linkCopies)
    .toolbar(.hidden, for: .navigationBar)
    .accessibilityAction(.escape, viewModel.onBack)
    .onAppear { viewModel.onAppear() }
    // A conversation deleted under the screen takes the screen with it
    .onChange(of: state.isGone) { _, gone in
      if gone { viewModel.onBack() }
    }
    .task {
      guard let observeTorForAll else { return }
      for await next in observeTorForAll() { torForAll = next }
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

  /// A tap on a link: it opens the page in whatever app takes it, and in a whistle thread or
  /// over Tor asks first, with the whole address.
  private func openLink(_ url: String) {
    switch LinkTapAction.of(url, confirmsLinks: viewModel.state.confirmsLinks || torForAll) {
    case .open(let url): openExternally(url)
    case .confirm(let url): linkToConfirm = url
    }
  }

  private func openExternally(_ url: String) {
    LinkOpener.open(url, using: openURL) { notifier?.show($0) }
  }

  /// A long press on a link: the address goes to the pasteboard, on this phone only and for a
  /// minute (`SensitivePasteboard`), with a haptic and a note.
  private func copyLink(_ url: String) {
    SensitivePasteboard.copy(url)
    linkCopies += 1
    notifier?.show(.chatLinkCopied)
  }
}

/// The screen's content for `state`, without the view model: the header, the three tabs, and the
/// chosen tab's list (`ConversationMediaContent`).
struct ConversationMediaContent: View {
  let state: ConversationMediaUiState
  let onBack: () -> Void
  let onTabSelected: (MediaTab) -> Void
  let onAttachmentAction: (AttachmentUi, AttachmentAction) -> Void
  let onFileClick: (AttachmentUi) -> Void
  let onLinkClick: (String) -> Void
  let onLinkLongClick: (String) -> Void
  let onLoadMore: (MediaTab) -> Void

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    VStack(spacing: 0) {
      MediaHeader(subtitle: state.conversation?.displayName, onBack: onBack)
      MediaTabs(selected: state.tab, onSelect: onTabSelected)
      switch state.tab {
      case .media:
        TabBody(content: state.media, tab: .media) {
          MediaGrid(content: state.media, onAction: onAttachmentAction) { onLoadMore(.media) }
        }
      case .links:
        TabBody(content: state.links, tab: .links) {
          LinkList(content: state.links, onClick: onLinkClick, onLongClick: onLinkLongClick) {
            onLoadMore(.links)
          }
        }
      case .files:
        TabBody(content: state.files, tab: .files) {
          FileList(content: state.files, onFileClick: onFileClick, onAction: onAttachmentAction) {
            onLoadMore(.files)
          }
        }
      }
    }
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(theme.colorScheme.background.color.ignoresSafeArea())
  }
}

/// The sizes and alphas of the screen: nyx-android's literals.
enum MediaScreenDefaults {
  /// Columns of the Media grid.
  static let gridColumns = 3
  /// The grey of the secondary lines.
  static let metaAlpha: Float = 0.75
}

private struct MediaHeader: View {
  let subtitle: String?
  let onBack: () -> Void

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    HStack(spacing: NyxDimensions.spacingSmall) {
      NyxIconButton(size: NyxDimensions.minTouchTarget, action: onBack) {
        NyxIconView(
          icon: .chevronLeft, size: NyxDimensions.iconSizeMedium,
          label: L10n.string(.contentDescBack)
        )
        .foregroundStyle(theme.colorScheme.onBackground)
      }

      VStack(alignment: .leading, spacing: 0) {
        Text(L10n.string(.mediaScreenTitle))
          .nyxTextStyle(NyxTypography.titleMedium)
          .foregroundStyle(theme.colorScheme.onBackground)
          .lineLimit(1)
          .truncationMode(.tail)
          .accessibilityAddTraits(.isHeader)
        if let subtitle, !KotlinText.isBlank(subtitle) {
          Text(subtitle)
            .nyxTextStyle(NyxTypography.bodySmall)
            .foregroundStyle(
              theme.colorScheme.onBackground.copy(alpha: MediaScreenDefaults.metaAlpha)
            )
            .lineLimit(1)
            .truncationMode(.tail)
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(NyxDimensions.spacingSmall)
  }
}

/// The three tabs, styled as the chat list's filters: the chosen one glass, the others flat.
private struct MediaTabs: View {
  let selected: MediaTab
  let onSelect: (MediaTab) -> Void

  var body: some View {
    HStack(spacing: NyxDimensions.spacingSmall) {
      ForEach(MediaTab.allCases, id: \.self) { tab in
        FilterButton(L10n.string(tab.labelKey), isSelected: tab == selected) { onSelect(tab) }
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)
    .padding(.horizontal, NyxDimensions.contentPaddingHorizontal)
    .padding(.vertical, NyxDimensions.spacingSmall)
  }
}

/// A tab's list, or what stands in for it: the spinner while the first page loads, the empty line
/// when there are no rows. A list with no rows yet that has older ones to read (the Links tab,
/// whose window counts messages) stays drawn, under the spinner, since it is what asks for the next
/// page.
private struct TabBody<Row: Sendable & Hashable, List: View>: View {
  let content: MediaTabRows<Row>
  let tab: MediaTab
  @ViewBuilder let list: () -> List

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    if content.isLoading {
      LoadingSpinner()
    } else if content.items.isEmpty && content.hasMore {
      ZStack {
        list()
        LoadingSpinner()
      }
    } else if content.items.isEmpty {
      Text(L10n.string(tab.emptyKey))
        .nyxTextStyle(NyxTypography.bodyMedium)
        .foregroundStyle(theme.colorScheme.onBackground.copy(alpha: MediaScreenDefaults.metaAlpha))
        .multilineTextAlignment(.center)
        .padding(NyxDimensions.screenPaddingHorizontal)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    } else {
      list()
    }
  }
}

private struct LoadingSpinner: View {
  @Environment(\.nyxTheme) private var theme

  var body: some View {
    ProgressView()
      .progressViewStyle(.circular)
      .tint(theme.colorScheme.onBackground.copy(alpha: WhistleDefaults.progressAlpha).color)
      .accessibilityLabel(L10n.string(.mediaLoading))
      .frame(maxWidth: .infinity, maxHeight: .infinity)
  }
}

/// Asks for the next page while the end of the list is on screen. The sentinel is drawn only once
/// the lazy list has reached the end of its rows, and its task starts again for each page that
/// lands (`rowsRead`, which a window of messages moves even when it adds no row), so a list that is
/// still short of the screen's end asks again.
private struct LoadMoreSentinel: View {
  let rowsRead: Int
  let hasMore: Bool
  let onLoadMore: () -> Void

  var body: some View {
    if hasMore {
      Color.clear
        .frame(height: 1)
        .task(id: rowsRead) { onLoadMore() }
    }
  }
}

/// The date of a message as the screen prints it, short and in the user's language and the order it
/// uses ("12 Mar 2026").
func mediaDate(_ timestamp: Int64, locale: Locale = L10n.locale) -> String {
  let formatter = DateFormatter()
  formatter.locale = inAppScript(locale)
  formatter.setLocalizedDateFormatFromTemplate("dMMMy")
  return formatter.string(from: Date(timeIntervalSince1970: Double(timestamp) / 1_000))
}

private struct MediaGrid: View {
  let content: MediaTabRows<MediaEntry>
  let onAction: (AttachmentUi, AttachmentAction) -> Void
  let onLoadMore: () -> Void

  var body: some View {
    ScrollView {
      let columns = Array(
        repeating: GridItem(.flexible(), spacing: NyxDimensions.attachmentAlbumGap),
        count: MediaScreenDefaults.gridColumns)
      LazyVGrid(
        columns: columns, spacing: NyxDimensions.attachmentAlbumGap
      ) {
        ForEach(content.items, id: \.item.id) { entry in
          MediaCell(entry: entry, onAction: onAction)
        }
        LoadMoreSentinel(
          rowsRead: content.rowsRead, hasMore: content.hasMore, onLoadMore: onLoadMore)
      }
      .padding(.horizontal, NyxDimensions.contentPaddingHorizontal)
      .padding(.vertical, NyxDimensions.spacingSmall)
    }
  }
}

/// One thumbnail, drawn by the tile the chat's albums use for a cell, so it carries the same state
/// (a blurred thumbnail until the picture decodes, the ring while it downloads, the broken-picture
/// glyph) and the same taps: the viewer for an item that is here, its export menu on a long press.
/// An item that is not here downloads on a tap anywhere on it, not only on its control.
private struct MediaCell: View {
  let entry: MediaEntry
  let onAction: (AttachmentUi, AttachmentAction) -> Void

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    let item = entry.item
    let label = L10n.string(
      item.kind == .video ? .mediaCellVideo : .mediaCellPhoto, mediaDate(entry.timestamp))
    let cell = AlbumCell(position: 1, total: 1, onFailure: { _, _ in }, label: label)
    let onTile = theme.colorScheme.onBackground
    let tile = ZStack {
      if item.kind == .video {
        VideoTile(item: item, onBubble: onTile, onAction: onAction, cell: cell)
      } else {
        ImageTile(item: item, onBubble: onTile, onAction: onAction, cell: cell)
      }
    }
    .aspectRatio(1, contentMode: .fit)
    .clipShape(RoundedRectangle(cornerRadius: NyxDimensions.cornerRadiusSmall))
    if item.actions.contains(.download) {
      tile.onTapGesture { onAction(item, .download) }
        .accessibilityAction(named: L10n.string(.attachmentActionDownload)) {
          onAction(item, .download)
        }
    } else {
      tile
    }
  }
}

private struct LinkList: View {
  let content: MediaTabRows<LinkEntry>
  let onClick: (String) -> Void
  let onLongClick: (String) -> Void
  let onLoadMore: () -> Void

  var body: some View {
    ScrollView {
      LazyVStack(spacing: NyxDimensions.spacingSmall) {
        ForEach(content.items, id: \.id) { entry in
          LinkRow(entry: entry, onClick: onClick, onLongClick: onLongClick)
        }
        LoadMoreSentinel(
          rowsRead: content.rowsRead, hasMore: content.hasMore, onLoadMore: onLoadMore)
      }
      .padding(.horizontal, NyxDimensions.contentPaddingHorizontal)
      .padding(.vertical, NyxDimensions.spacingSmall)
    }
  }
}

/// A link: its stored preview's picture and title when the message has them, the address as the
/// text has it otherwise (a look-alike host in its punycode form, as the confirmation shows it),
/// the stored description, and the site with the date. A tap opens it and a long press copies it.
private struct LinkRow: View {
  let entry: LinkEntry
  let onClick: (String) -> Void
  let onLongClick: (String) -> Void

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    let shape = AttachmentBubbleDefaults.tileShape
    let onSurface = theme.colorScheme.onBackground
    let address = LinkDetector.displayUrl(entry.shown).shown
    let openLabel = L10n.string(.mediaActionOpenLink)
    let copyLabel = L10n.string(.mediaActionCopyLink)
    HStack(spacing: NyxDimensions.spacingSmall) {
      ZStack {
        onSurface.copy(alpha: AttachmentBubbleDefaults.placeholderAlpha).color
        if entry.hasThumb {
          // Asked of the image loader by the message id alone, as the chat's card does: the bytes
          // reach only the hardened decoder
          AttachmentImage(ref: .linkPreview(messageId: entry.messageId), label: nil)
        } else {
          NyxIconView(icon: .link, size: NyxDimensions.attachmentFileIconSize, label: nil)
            .foregroundStyle(onSurface)
        }
      }
      .frame(
        width: NyxDimensions.attachmentFileIconTile, height: NyxDimensions.attachmentFileIconTile
      )
      .clipShape(shape)

      VStack(alignment: .leading, spacing: NyxDimensions.textGapTight) {
        Text(entry.title ?? address)
          .nyxTextStyle(NyxTypography.bodyMedium)
          .foregroundStyle(onSurface)
          .lineLimit(2)
          .truncationMode(.tail)
        if let description = entry.pageDescription {
          Text(description)
            .nyxTextStyle(NyxTypography.bodySmall)
            .foregroundStyle(onSurface.copy(alpha: MediaScreenDefaults.metaAlpha))
            .lineLimit(2)
            .truncationMode(.tail)
        }
        Text(L10n.string(.mediaLinkMeta, entry.host, mediaDate(entry.timestamp)))
          .nyxTextStyle(NyxTypography.bodySmall)
          .foregroundStyle(onSurface.copy(alpha: MediaScreenDefaults.metaAlpha))
          .lineLimit(1)
          .truncationMode(.tail)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
    .padding(NyxDimensions.spacingSmall)
    .overlay {
      shape.strokeBorder(
        onSurface.copy(alpha: AttachmentBubbleDefaults.borderAlpha).color,
        lineWidth: NyxDimensions.borderWidthThin)
    }
    .contentShape(shape)
    .clipShape(shape)
    .accessibilityElement(children: .combine)
    .accessibilityAddTraits(.isButton)
    .onTapGesture { onClick(entry.url) }
    .onLongPressGesture { onLongClick(entry.url) }
    .accessibilityAction(named: openLabel) { onClick(entry.url) }
    .accessibilityAction(named: copyLabel) { onLongClick(entry.url) }
  }
}

private struct FileList: View {
  let content: MediaTabRows<MediaEntry>
  let onFileClick: (AttachmentUi) -> Void
  let onAction: (AttachmentUi, AttachmentAction) -> Void
  let onLoadMore: () -> Void

  var body: some View {
    ScrollView {
      LazyVStack(spacing: NyxDimensions.spacingSmall) {
        ForEach(content.items, id: \.item.id) { entry in
          FileRow(entry: entry, onFileClick: onFileClick, onAction: onAction)
        }
        LoadMoreSentinel(
          rowsRead: content.rowsRead, hasMore: content.hasMore, onLoadMore: onLoadMore)
      }
      .padding(.horizontal, NyxDimensions.contentPaddingHorizontal)
      .padding(.vertical, NyxDimensions.spacingSmall)
    }
  }
}

/// A file: its name, its size and the date of its message, and where it stands when it is not here
/// (the ring while it downloads, Download for a remote one, the line for one that cannot be had). A
/// tap downloads a remote file and raises the export menu of one that is here, where the
/// conversation lets items out; in a whistle thread a file that is here has no tap.
private struct FileRow: View {
  let entry: MediaEntry
  let onFileClick: (AttachmentUi) -> Void
  let onAction: (AttachmentUi, AttachmentAction) -> Void

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    let item = entry.item
    let shape = AttachmentBubbleDefaults.tileShape
    let onSurface = theme.colorScheme.onBackground
    let model = AttachmentTileModel.of(item)
    let tapLabel: String? =
      item.actions.contains(.download)
      ? L10n.string(.attachmentActionDownload)
      : item.actions.contains(.export) ? L10n.string(.chatMoreOptions) : nil
    HStack(spacing: NyxDimensions.spacingSmall) {
      NyxIconView(
        icon: .fileDescription, size: NyxDimensions.attachmentFileIconSize,
        label: L10n.string(.attachmentContentDescFile)
      )
      .foregroundStyle(onSurface)
      .frame(
        width: NyxDimensions.attachmentFileIconTile, height: NyxDimensions.attachmentFileIconTile
      )
      .background(onSurface.copy(alpha: AttachmentBubbleDefaults.placeholderAlpha), in: shape)

      VStack(alignment: .leading, spacing: NyxDimensions.textGapTight) {
        Text(item.name ?? L10n.string(.attachmentPreviewFile))
          .nyxTextStyle(NyxTypography.bodyMedium)
          .foregroundStyle(onSurface)
          .lineLimit(2)
          .truncationMode(.tail)
        Text(
          L10n.string(.mediaFileMeta, formatShortFileSize(item.size), mediaDate(entry.timestamp))
        )
        .nyxTextStyle(NyxTypography.bodySmall)
        .foregroundStyle(onSurface.copy(alpha: AttachmentBubbleDefaults.metaAlpha))
        .lineLimit(1)
        .truncationMode(.tail)
        StatusLineView(line: model.status, onBubble: onSurface)
      }
      .frame(maxWidth: .infinity, alignment: .leading)
      .contentShape(Rectangle())
      .accessibilityElement(children: .combine)
      .onTapGesture { if tapLabel != nil { onFileClick(item) } }
      .accessibilityAction(named: tapLabel ?? "") { if tapLabel != nil { onFileClick(item) } }

      TileControlView(control: model.control, item: item, onBubble: onSurface, onAction: onAction)
    }
    .padding(NyxDimensions.spacingSmall)
    .overlay {
      shape.strokeBorder(
        onSurface.copy(alpha: AttachmentBubbleDefaults.borderAlpha).color,
        lineWidth: NyxDimensions.borderWidthThin)
    }
    .clipShape(shape)
  }
}
