import NyxDesignSystem
import NyxDomain
import NyxL10n
import NyxProtocol
import SwiftUI

extension View {
  /// The gap that separates one run from the next. Added rather than zeroed, so rows inside a run
  /// carry no top padding at all and the list's own spacing is the only space between them.
  @ViewBuilder
  fileprivate func runSpacing(_ startsRun: Bool) -> some View {
    if startsRun {
      padding(.top, NyxDimensions.messageRunGap)
    } else {
      self
    }
  }
}

extension View {
  /// The padding inside a bubble. An edge-to-edge one has none, and a view-once one keeps only the
  /// sides: its line is already as tall as a touch target.
  fileprivate func bubblePadding(edgeToEdge: Bool, viewOnce: Bool, bare: Bool = false)
    -> some View
  {
    padding(.horizontal, edgeToEdge || bare ? 0 : NyxDimensions.messageBubblePadding)
      .padding(
        .vertical, edgeToEdge || viewOnce ? 0 : NyxDimensions.messageBubblePadding)
  }

  /// The bubble's fill, left out when the message is big emoji drawn without one.
  @ViewBuilder
  fileprivate func bubbleBackground(
    _ fill: some ShapeStyle, in shape: some Shape, bare: Bool
  ) -> some View {
    if bare { self } else { background(fill, in: shape) }
  }
}

/// The size a text of one to five emoji and nothing else is drawn at, without a bubble; nil for
/// any other message.
private func bigEmojiSize(
  content: String, media: MediaSummary?, quote: QuoteUi?, viewOnce: ViewOnceUi?,
  preview: LinkPreviewUi?, mentions: [Mention]
) -> CGFloat? {
  if media != nil || quote != nil || viewOnce != nil || preview != nil || !mentions.isEmpty {
    return nil
  }
  return switch EmojiOnly.count(content) {
  case 1: 48
  case 2: 40
  case 3: 32
  case 4: 28
  case 5: 24
  default: nil
  }
}

/// A message we sent: accent bubble pinned to the end edge, with the failed mark beside its
/// timestamp when it was not sent. No avatar and no name: the side of the screen is the
/// attribution.
///
/// `content` is the text, or the caption of an attachment message; a blank caption draws nothing.
/// `startsRun` says whether this row opens a turn, and so carries the gap above it. `media` holds
/// the attachment items the bubble carries above the caption, or nil for a text. `canRetry` says
/// whether a FAILED message shows the retry affordance: false in a conversation that takes nothing
/// new, a closed whistle or a group we left. `onCancelClick` is called from the cancel affordance
/// an attachment message still being sent shows (`docs/protocols/attachments.md`, "On the device"),
/// and `onAttachmentAction` from its tiles. `searchQuery` is the in-conversation search being
/// shown, whose matches in `content` are marked, and `isCurrentSearchMatch` says this bubble holds
/// the match the search is parked on, marked stronger. `preview` is the link preview card drawn
/// under the text, nil for a message without one, and `messageId` the id its picture is asked for
/// by; `onLinkClick` is a tap on a link in the text or on the card, with the address to open, and
/// `onLinkCopy` the copy of a link in the text.
struct OwnMessageRow: View {
  let content: String
  let time: String
  let status: MessageStatus
  let startsRun: Bool
  var endsRun = true
  var media: MediaSummary?
  var playback: PlaybackUi?
  /// What this message replies to, drawn at the top of the bubble, with the name of its author
  /// already resolved; nil for a message that is not a reply.
  var quote: QuoteUi?
  var quoteAuthor = ""
  var onQuoteClick: () -> Void = {}
  var canRetry = true
  var onRetryClick: () -> Void = {}
  var onCancelClick: () -> Void = {}
  var onAttachmentAction: (AttachmentUi, AttachmentAction) -> Void = { _, _ in }
  var onVoiceSeek: (AttachmentUi, Float) -> Void = { _, _ in }
  var onVoiceSpeedCycle: () -> Void = {}
  var searchQuery = ""
  var isCurrentSearchMatch = false
  var preview: LinkPreviewUi?
  var messageId = ""
  var onLinkClick: (String) -> Void = { _ in }
  var onLinkCopy: (String) -> Void = { _ in }
  /// The mentions of the text that name a member of the group, drawn as the links are.
  var mentions: [Mention] = []
  /// The message carries a disappearing-messages lifetime, which its time line marks with a timer.
  var timed: Int?
  /// The placeholder a view-once photo or video is drawn as, in place of its item and text.
  var viewOnce: ViewOnceUi?
  var onViewOnceClick: () -> Void = {}
  /// When the message is to be sent, while it waits on this device: the bubble says so, with a
  /// clock, in place of its time, and a tap on it opens `onScheduledClick`'s menu.
  var scheduledAt: Int64?
  var onScheduledClick: (() -> Void)?
  /// The reminder on this note: a line under the bubble says when it fires.
  var reminder: NoteReminder?
  /// The author replaced the text after sending it: "Edited" stands before the time.
  var edited = false
  /// The message is pinned in the chat: a pin stands before its time.
  var pinned = false
  /// The reactions on the bubble's bottom edge, nil for a message without one, a tap on a chip of it with its
  /// emoji, and its long press, which names who reacted; nil where the chat has only two people.
  var reactions: ReactionStripUi?
  var onReactionClick: (String) -> Void = { _ in }
  var onShowReactors: ((String?) -> Void)?

  @Environment(\.nyxTheme) private var theme

  /// Whether a message of `status` shows the retry affordance under its bubble.
  static func showsRetry(status: MessageStatus, canRetry: Bool) -> Bool {
    status == .failed && canRetry
  }

  /// What goes under the bubble of a message of `status` carrying `media`: the reason a failed
  /// attachment message gives, Retry unless its source is gone, and Cancel while the send can still
  /// be cancelled; nil for nothing.
  static func footer(status: MessageStatus, media: MediaSummary?, canRetry: Bool)
    -> (failureText: String?, showsRetry: Bool, showsCancel: Bool)?
  {
    let canCancel = media?.canCancel == true
    guard status == .failed || canCancel else { return nil }
    return (
      failureText: status == .failed ? media?.failure.map(sendFailureText) : nil,
      showsRetry: showsRetry(status: status, canRetry: canRetry)
        && media?.failure != .sourceGone,
      showsCancel: canCancel
    )
  }

  var body: some View {
    // An accent that has not landed yet is dimmed: with no delivery glyphs, the dimmed bubble is
    // what tells "on its way" or "not sent" from sent
    let bubbleAlpha =
      switch status {
      case .sending, .failed, .scheduled: Double(MessageItemDefaults.pendingBubbleAlpha)
      default: 1.0
      }
    // The bubble is the translucent accent over the background, so its text is the content
    // colour: white on the dark palette, ink on the light one
    let onBubble = theme.colors.content
    let edge = isEdgeToEdgeMedia(media, quote: quote, preview: preview)
    let emojiSize =
      scheduledAt == nil
      ? bigEmojiSize(
        content: content, media: media, quote: quote, viewOnce: viewOnce, preview: preview,
        mentions: mentions) : nil
    // Without its bubble the time line sits on the chat, so it takes the surface's content colour
    let metaTint = emojiSize == nil ? onBubble : theme.colorScheme.onSurface
    let metaOnPicture = edge && KotlinText.isBlank(content)
    let shape = MessageItemDefaults.ownBubbleShape(joinsAbove: !startsRun, joinsBelow: !endsRun)
    let fill = MessageItemDefaults.ownBubbleFill(
      theme.colors.accentBrush, alpha: Float(bubbleAlpha), over: theme.colors.background)
    let inlineMeta = media?.carriesInlineMeta == true && viewOnce == nil
    let metaLine = HStack(spacing: NyxDimensions.messageRowSpacing) {
      if let timed {
        TimedMark(secs: timed, tint: metaTint.copy(alpha: MessageItemDefaults.metaAlpha))
      }
      if edited { EditedMark(tint: metaTint.copy(alpha: MessageItemDefaults.metaAlpha)) }
      if pinned { PinnedMark(tint: metaTint.copy(alpha: MessageItemDefaults.metaAlpha)) }
      if let scheduledAt {
        // A scheduled message has no time of its own yet: it says when it goes
        ScheduledMeta(at: scheduledAt, tint: metaTint.copy(alpha: MessageItemDefaults.metaAlpha))
      } else {
        Text(time)
          .nyxTextStyle(NyxTypography.bodySmall)
          .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
          .foregroundStyle(metaTint.copy(alpha: MessageItemDefaults.metaAlpha))
      }

      MessageStatusIcon(status: status)
    }

    VStack(alignment: .trailing, spacing: 0) {
      ReplyColumn(alignment: .trailing) {
        if let quote {
          QuoteBlock(quote: quote, author: quoteAuthor, onBubble: onBubble, onClick: onQuoteClick)
            .padding(.bottom, NyxDimensions.messageRowSpacing)
            .replyQuote()
        }

        VStack(alignment: .trailing, spacing: 0) {
          if let media {
            AttachmentItems(
              media: media, onBubble: onBubble, edgeToEdge: edge,
              meta: MediaMeta.onPicture(
                edgeToEdge: edge, content: content, time: time, timed: timed,
                failed: status == .failed, scheduledAt: scheduledAt),
              inlineMeta: inlineMeta ? AnyView(metaLine) : nil,
              playback: playback, onAction: onAttachmentAction,
              onSeek: onVoiceSeek, onSpeedCycle: onVoiceSpeedCycle)
            if !KotlinText.isBlank(content) && !edge {
              Spacer().frame(height: NyxDimensions.messageRowSpacing)
            }
          }

          if !metaOnPicture {
            // Under edge-to-edge pictures the caption and the time line keep the bubble's padding
            VStack(alignment: .trailing, spacing: 0) {
              if let viewOnce {
                ViewOnceBubble(viewOnce: viewOnce, onBubble: onBubble, onClick: onViewOnceClick) {
                  metaLine
                }
              } else {
                if media == nil || !KotlinText.isBlank(content) {
                  MessageBodyText(
                    text: content, color: onBubble, searchQuery: searchQuery,
                    isCurrentSearchMatch: isCurrentSearchMatch,
                    onLinkClick: onLinkClick, onLinkCopy: onLinkCopy, mentions: mentions,
                    emojiSize: emojiSize)
                }

                if let preview {
                  Spacer().frame(height: NyxDimensions.messageRowSpacing)
                  LinkPreviewCard(
                    preview: preview, messageId: messageId, onBubble: onBubble,
                    onClick: { onLinkClick(preview.url) })
                }

                if !inlineMeta {
                  Spacer().frame(height: NyxDimensions.messageRowSpacing)

                  metaLine
                }
              }
            }
            .padding(edge ? NyxDimensions.messageBubblePadding : 0)
          }
        }
      }
      // Bare emoji is not dimmed by its fill, so the pending state dims the emoji and its time. The
      // dimmed accent alone is hard to tell on a dark screen, so what has not left this phone dims
      // its text and pictures too
      .opacity(emojiSize != nil || status == .sending ? bubbleAlpha : 1)
      .bubblePadding(edgeToEdge: edge, viewOnce: viewOnce != nil, bare: emojiSize != nil)
      .bubbleBackground(fill, in: shape, bare: emojiSize != nil)
      .scheduledBubbleTap(onScheduledClick, scheduled: scheduledAt != nil, shape: shape)
      // The pictures of an edge-to-edge bubble run to its edge, so its shape cuts them
      .clipShapeUnless(!edge, shape)
      .reactionsOnEdge(
        reactions, sent: true,
        bubbleFill: metaOnPicture || emojiSize != nil ? nil : AnyShapeStyle(fill),
        onToggle: onReactionClick, onShowReactors: onShowReactors
      )
      .bubbleWidth(edgeToEdge: edge, media: media, alignment: .trailing)

      if let reminder { ReminderLine(reminder: reminder) }

      // Under a failed attachment message, the reason the transfer layer knows, then Retry
      // and Cancel on one line; a text has only Retry
      if let footer = Self.footer(status: status, media: media, canRetry: canRetry) {
        VStack(alignment: .trailing, spacing: 0) {
          if let text = footer.failureText {
            Text(text)
              .nyxTextStyle(NyxTypography.bodySmall)
              .foregroundStyle(theme.colors.errorText)
              .padding(.horizontal, NyxDimensions.spacingXSmall)
          }
          HStack(spacing: NyxDimensions.spacingSmall) {
            if footer.showsRetry {
              RetryAffordance(onRetryClick: onRetryClick)
            }
            if footer.showsCancel {
              CancelAffordance(onCancelClick: onCancelClick)
            }
          }
        }
      }
    }
    .frame(maxWidth: .infinity, alignment: .trailing)
    .padding(.horizontal, NyxDimensions.contentPaddingHorizontal)
    .runSpacing(startsRun)
  }
}

extension View {
  /// A scheduled bubble opens the menu of its message on a tap or a long press; any other bubble
  /// is left as it is.
  @ViewBuilder
  fileprivate func scheduledBubbleTap(
    _ onClick: (() -> Void)?, scheduled: Bool, shape: some Shape
  ) -> some View {
    if scheduled, let onClick {
      contentShape(shape)
        .onTapGesture(perform: onClick)
        .onLongPressGesture(perform: onClick)
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(named: L10n.string(.scheduleBubbleAction), onClick)
    } else {
      self
    }
  }
}

/// A message someone else sent: glass bubble on the start edge. `senderName` is read by VoiceOver
/// on every bubble; with `showSenderName` it is also drawn as a small label at the top of the
/// bubble, the first of a run in a group.
/// `searchQuery`, `isCurrentSearchMatch`, `preview`, `messageId`, `onLinkClick` and `onLinkCopy`
/// are as for `OwnMessageRow`.
struct OtherMessageRow: View {
  let content: String
  let time: String
  let startsRun: Bool
  var endsRun = true
  var senderName = ""
  var showSenderName = false
  var media: MediaSummary?
  var playback: PlaybackUi?
  /// What this message replies to, drawn at the top of the bubble, with the name of its author
  /// already resolved; nil for a message that is not a reply.
  var quote: QuoteUi?
  var quoteAuthor = ""
  var onQuoteClick: () -> Void = {}
  var onAttachmentAction: (AttachmentUi, AttachmentAction) -> Void = { _, _ in }
  var onVoiceSeek: (AttachmentUi, Float) -> Void = { _, _ in }
  var onVoiceSpeedCycle: () -> Void = {}
  var searchQuery = ""
  var isCurrentSearchMatch = false
  var preview: LinkPreviewUi?
  var messageId = ""
  var onLinkClick: (String) -> Void = { _ in }
  var onLinkCopy: (String) -> Void = { _ in }
  var mentions: [Mention] = []
  /// As for `OwnMessageRow`.
  var timed: Int?
  var viewOnce: ViewOnceUi?
  var onViewOnceClick: () -> Void = {}
  var edited = false
  var pinned = false
  var reactions: ReactionStripUi?
  var onReactionClick: (String) -> Void = { _ in }
  var onShowReactors: ((String?) -> Void)?

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    let onSurface = theme.colorScheme.onSurface
    let edge = isEdgeToEdgeMedia(media, quote: quote, preview: preview)
    let emojiSize = bigEmojiSize(
      content: content, media: media, quote: quote, viewOnce: viewOnce, preview: preview,
      mentions: mentions)
    let metaOnPicture = edge && KotlinText.isBlank(content)
    let shape = MessageItemDefaults.otherBubbleShape(joinsAbove: !startsRun, joinsBelow: !endsRun)
    let fill = MessageItemDefaults.otherBubbleFill(
      onSurface: onSurface, over: theme.colors.background)
    let inlineMeta = media?.carriesInlineMeta == true && viewOnce == nil
    let metaLine = HStack(spacing: NyxDimensions.messageRowSpacing) {
      if let timed {
        TimedMark(secs: timed, tint: onSurface.copy(alpha: MessageItemDefaults.metaAlpha))
      }
      if edited { EditedMark(tint: onSurface.copy(alpha: MessageItemDefaults.metaAlpha)) }
      if pinned { PinnedMark(tint: onSurface.copy(alpha: MessageItemDefaults.metaAlpha)) }
      Text(time)
        .nyxTextStyle(NyxTypography.bodySmall)
        .dynamicTypeSize(...DynamicTypeSize.xxxLarge)
        .foregroundStyle(onSurface.copy(alpha: MessageItemDefaults.metaAlpha))
    }

    HStack(alignment: .top, spacing: 0) {
      ReplyColumn(alignment: .leading) {
        VStack(alignment: .leading, spacing: 0) {
          if showSenderName {
            Text(senderName)
              .nyxTextStyle(NyxTypography.bodySmall)
              .foregroundStyle(onSurface.copy(alpha: MessageItemDefaults.metaAlpha))
              .lineLimit(1)
              .truncationMode(.tail)
              .padding(edge ? NyxDimensions.messageBubblePadding : 0)
              .padding(.top, !edge && viewOnce != nil ? NyxDimensions.messageBubblePadding : 0)
            if !edge { Spacer().frame(height: NyxDimensions.messageRowSpacing) }
          } else if !senderName.isEmpty {
            // No label is drawn, but VoiceOver still names the sender
            Color.clear.frame(width: 0, height: 0)
              .accessibilityElement()
              .accessibilityLabel(senderName)
          }
        }
        if let quote {
          QuoteBlock(
            quote: quote, author: quoteAuthor, onBubble: onSurface, onClick: onQuoteClick,
            bubbleFill: fill
          )
          .padding(.bottom, NyxDimensions.messageRowSpacing)
          .replyQuote()
        }

        VStack(alignment: .leading, spacing: 0) {
          if let media {
            AttachmentItems(
              media: media, onBubble: onSurface, edgeToEdge: edge,
              meta: MediaMeta.onPicture(
                edgeToEdge: edge, content: content, time: time, timed: timed, failed: false),
              inlineMeta: inlineMeta ? AnyView(metaLine) : nil,
              playback: playback, onAction: onAttachmentAction,
              onSeek: onVoiceSeek, onSpeedCycle: onVoiceSpeedCycle)
            if !KotlinText.isBlank(content) && !edge {
              Spacer().frame(height: NyxDimensions.messageRowSpacing)
            }
          }

          if !metaOnPicture {
            // Under edge-to-edge pictures the caption and the time line keep the bubble's padding
            VStack(alignment: .leading, spacing: 0) {
              if let viewOnce {
                ViewOnceBubble(viewOnce: viewOnce, onBubble: onSurface, onClick: onViewOnceClick) {
                  metaLine
                }
              } else {
                if media == nil || !KotlinText.isBlank(content) {
                  MessageBodyText(
                    text: content, color: MessageItemDefaults.dimmedText(onSurface, over: fill),
                    markColor: onSurface,
                    searchQuery: searchQuery, isCurrentSearchMatch: isCurrentSearchMatch,
                    onLinkClick: onLinkClick, onLinkCopy: onLinkCopy, mentions: mentions,
                    emojiSize: emojiSize)
                }

                if let preview {
                  Spacer().frame(height: NyxDimensions.messageRowSpacing)
                  LinkPreviewCard(
                    preview: preview, messageId: messageId, onBubble: onSurface,
                    onClick: { onLinkClick(preview.url) }, bubbleFill: fill)
                }

                if !inlineMeta {
                  Spacer().frame(height: NyxDimensions.messageRowSpacing)

                  metaLine
                }
              }
            }
            .padding(edge ? NyxDimensions.messageBubblePadding : 0)
          }
        }
      }
      .bubblePadding(edgeToEdge: edge, viewOnce: viewOnce != nil, bare: emojiSize != nil)
      .bubbleBackground(fill.color, in: shape, bare: emojiSize != nil)
      // The pictures of an edge-to-edge bubble run to its edge, so its shape cuts them
      .clipShapeUnless(!edge, shape)
      .overlay {
        if emojiSize == nil {
          shape
            .strokeBorder(
              MessageItemDefaults.otherBubbleBorder(onSurface: onSurface, over: fill).color,
              lineWidth: NyxDimensions.borderWidthThin)
        }
      }
      .reactionsOnEdge(
        reactions, sent: false,
        bubbleFill: metaOnPicture || emojiSize != nil ? nil : AnyShapeStyle(fill),
        onToggle: onReactionClick, onShowReactors: onShowReactors
      )
      .bubbleWidth(edgeToEdge: edge, media: media, alignment: .leading)
      Spacer(minLength: 0)
    }
    .padding(.horizontal, NyxDimensions.contentPaddingHorizontal)
    .runSpacing(startsRun)
  }
}

/// A bubble's text, with its web links tappable and the in-conversation search's matches marked
/// when there is a query.
///
/// - **Links** come from `LinkDetector` and are underlined, in the same `AttributedString` as the
///   search marks, so a link and a mark can overlap. A tap goes to `onLinkClick`, which decides how
///   the link opens; the text view resolves the tap against this text's own links (`LinkTag`), so
///   the system never opens one. A long press on the text is the row's own (the message menu): a
///   system context menu on the text would take it from the row. VoiceOver lists the links in its
///   links rotor, and a row with exactly one link also gets a "Copy link" action (`onLinkCopy`).
/// - **Marks** come from `ChatSearch.matchRanges`, the rule that picked this message, so what is
///   marked is what was counted.
///
/// With neither a link nor a match it is a plain `Text`.
struct MessageBodyText: View {
  @Environment(\.messageTextScale) private var textScale
  let text: String
  let color: NyxColor
  /// What a search match is marked in, when `color` is a blend that has lost the text's own alpha.
  var markColor: NyxColor?
  var searchQuery = ""
  var isCurrentSearchMatch = false
  var onLinkClick: (String) -> Void = { _ in }
  var onLinkCopy: (String) -> Void = { _ in }
  /// The mentions to draw: ranges of `text` that `MentionsCodec` passed and whose member the group
  /// knows. A mention is never a link, and it keeps formatting markers out of its range.
  var mentions: [Mention] = []
  /// The size of a text that is only one to five emoji, drawn larger and without a bubble.
  var emojiSize: CGFloat?

  private var bodyStyle: NyxTextStyle {
    var style = NyxTypography.chatMessageBody
    if let emojiSize {
      style.fontSize = emojiSize
      style.lineHeight = emojiSize * 1.2
    }
    return style.scaled(by: textScale)
  }

  var body: some View {
    let ranges = ChatSearch.matchRanges(text, query: searchQuery)
    // Whoever built the row, a range that does not fit this text is not drawn
    let mentions = MentionsCodec.validated(mentions, text: text)
    let links = Self.linksOutside(mentions, in: LinkDetector.links(text))
    let formatted = TextFormatting.parse(
      text, skip: links.map { $0.start..<$0.end },
      opaque: mentions.map { $0.start..<($0.start + $0.len) })
    if ranges.isEmpty && links.isEmpty && formatted.spans.isEmpty && mentions.isEmpty {
      Text(text)
        .nyxTextStyle(bodyStyle)
        .foregroundStyle(color)
    } else {
      let marked = Text(
        Self.marked(
          text, ranges: ranges, isCurrent: isCurrentSearchMatch,
          markFont: SearchHighlight.font(for: bodyStyle),
          color: color, markColor: markColor, links: links, mentions: mentions,
          formatted: formatted)
      )
      .nyxTextStyle(bodyStyle)
      .foregroundStyle(color)
      if links.isEmpty {
        marked
      } else {
        marked
          .environment(
            \.openURL,
            OpenURLAction { url in
              guard let address = LinkTag.address(of: url, in: links) else { return .discarded }
              onLinkClick(address)
              return .handled
            }
          )
          .modifier(SingleLinkCopyAction(link: LinkTag.onlyLink(in: links), copy: onLinkCopy))
      }
    }
  }

  /// The `links` that touch none of `mentions`: a mention wins over a link it overlaps.
  nonisolated static func linksOutside(_ mentions: [Mention], in links: [LinkDetector.TextLink])
    -> [LinkDetector.TextLink]
  {
    if mentions.isEmpty { return links }
    return links.filter { link in
      !mentions.contains { $0.start < link.end && link.start < $0.start + $0.len }
    }
  }

  /// `text` as `TextFormatting` shows it, with each of `links` underlined and tagged for
  /// `LinkTag`, in `color` as the text is, and each of `ranges`, offsets of its UTF-16 code units,
  /// marked by `SearchHighlight` in `color`, so a mark reads on the bubble it sits on. The links
  /// and the marks are offsets of `text` as written; the markers are taken out, so they are moved
  /// onto what is shown.
  nonisolated static func marked(
    _ text: String, ranges: [Range<Int>], isCurrent: Bool, markFont: Font,
    color: NyxColor, markColor: NyxColor? = nil, links: [LinkDetector.TextLink] = [],
    mentions: [Mention] = [],
    formatted: TextFormatting.Formatted? = nil
  ) -> AttributedString {
    let mentions = MentionsCodec.validated(mentions, text: text)
    let formatted =
      formatted
      ?? TextFormatting.parse(
        text, skip: links.map { $0.start..<$0.end },
        opaque: mentions.map { $0.start..<($0.start + $0.len) })
    let shown = formatted.text
    var attributed = AttributedString(shown)
    for span in formatted.spans {
      guard let range = attributed.range(ofUtf16: span.start..<span.end, in: shown) else {
        continue
      }
      let intent: InlinePresentationIntent
      switch span.style {
      case .bold: intent = .stronglyEmphasized
      case .italic: intent = .emphasized
      case .mono, .block: intent = .code
      case .strike:
        attributed[range].strikethroughStyle = .single
        continue
      }
      // An outer run's intent stays on what an inner span styles further
      for (run, existing) in attributed[range].runs.map({
        ($0.range, $0.inlinePresentationIntent ?? [])
      }) {
        attributed[run].inlinePresentationIntent = existing.union(intent)
      }
    }
    for (index, link) in links.enumerated() {
      guard
        let range = attributed.range(
          ofUtf16: formatted.shown(link.start)..<formatted.shown(link.end), in: shown)
      else { continue }
      attributed[range].link = LinkTag.url(index: index)
      attributed[range].underlineStyle = .single
      // The system draws a link in the tint unless its run has a colour of its own
      attributed[range].foregroundColor = color.color
    }
    // Styled as a link is, without the tap: the underline in the bubble's own colour
    for mention in mentions {
      guard
        let range = attributed.range(
          ofUtf16: formatted.shown(mention.start)..<formatted.shown(mention.start + mention.len),
          in: shown)
      else { continue }
      attributed[range].underlineStyle = .single
      attributed[range].foregroundColor = color.color
    }
    SearchHighlight.mark(
      &attributed, of: shown,
      ranges: ranges.map { formatted.shown($0.lowerBound)..<formatted.shown($0.upperBound) },
      content: markColor ?? color,
      font: markFont, isCurrent: isCurrent)
    return attributed
  }
}

/// The "Copy link" action VoiceOver offers on a row with exactly one link.
private struct SingleLinkCopyAction: ViewModifier {
  let link: LinkDetector.TextLink?
  let copy: (String) -> Void

  func body(content: Content) -> some View {
    if let link {
      content.accessibilityAction(named: L10n.string(.chatLinkCopy)) { copy(link.url) }
    } else {
      content
    }
  }
}

extension View {
  /// Tells VoiceOver which message the search is parked on, since the gold mark is visual only:
  /// Android's `currentMatchSemantics`. The state is read with the message, as the value of the
  /// row's own element, which `swipeToReply` makes one element or a container that keeps the
  /// parts of a bubble with attachment controls apart. A value, not a branch: a bubble that
  /// became or stopped being the current match would otherwise lose its state.
  func currentMatchSemantics(isCurrent: Bool) -> some View {
    accessibilityValue(isCurrent ? L10n.string(.chatSearchCurrentMatch) : "")
  }
}

/// The "Edited" mark before the time of a message whose author changed its text.
private struct EditedMark: View {
  let tint: NyxColor

  var body: some View {
    Text(L10n.string(.chatMessageEdited))
      .nyxTextStyle(NyxTypography.bodySmall)
      .foregroundStyle(tint)
  }
}

/// The pin beside the time of a pinned message.
private struct PinnedMark: View {
  let tint: NyxColor

  var body: some View {
    NyxIconView(
      icon: .pin, size: NyxDimensions.statusIconSize, label: L10n.string(.pinBubbleDescription)
    )
    .foregroundStyle(tint)
  }
}

/// The mark beside the time of a message that disappears.
struct TimedMark: View {
  let secs: Int
  let tint: NyxColor

  var body: some View {
    HStack(spacing: NyxDimensions.messageRowSpacing / 2) {
      NyxIconView(
        icon: .clock, size: NyxDimensions.statusIconSize, label: L10n.string(.chatMessageTimedDesc)
      )
      if let length = ChatItemModel.timerText(secs, width: .narrow) {
        Text(length)
          .nyxTextStyle(NyxTypography.bodySmall)
          .lineLimit(1)
          .fixedSize()
      }
    }
    .foregroundStyle(tint)
  }
}

/// What a view-once photo or video is in the list: a line saying what it is and, for a received
/// one that has not been opened, a tap that opens the viewer. The picture itself is never drawn
/// here.
struct ViewOnceBubble<Meta: View>: View {
  let viewOnce: ViewOnceUi
  let onBubble: NyxColor
  let onClick: () -> Void
  @ViewBuilder let meta: Meta
  @Environment(\.messageTextScale) private var textScale

  /// The words of a placeholder at `stage`.
  static func label(_ stage: ViewOnceStage) -> String {
    switch stage {
    case .toOpen: L10n.string(.viewOnceToOpen)
    case .opened: L10n.string(.viewOnceOpened)
    case .sent: L10n.string(.viewOnceSent)
    }
  }

  /// The eye of a placeholder at `stage`: open once the item was looked at, closed before.
  static func icon(_ stage: ViewOnceStage) -> NyxIcon {
    stage == .opened ? .eye : .eyeOff
  }

  var body: some View {
    let label = Self.label(viewOnce.stage)
    let line = HStack(spacing: NyxDimensions.spacingSmall) {
      NyxIconView(icon: Self.icon(viewOnce.stage), size: NyxDimensions.iconSizeMedium)
      Text(label).nyxTextStyle(NyxTypography.chatMessageBody.scaled(by: textScale))
      meta.padding(.leading, NyxDimensions.spacingSmall)
    }
    .foregroundStyle(onBubble)
    .frame(minHeight: NyxDimensions.minTouchTarget)
    if viewOnce.stage == .toOpen {
      Button(action: onClick) { line.contentShape(Rectangle()) }
        .buttonStyle(NyxPressStyle())
        .accessibilityLabel(label)
    } else {
      line.accessibilityElement(children: .combine)
    }
  }
}

/// The mark beside the timestamp of one of our own messages: the failed mark alone.
///
/// A product decision, taken on both platforms: SENDING, SENT, DELIVERED and READ draw nothing and
/// say nothing, so no clock, check or double check; the domain keeps the states. A FAILED message
/// draws the error outline in the app's inline-error red, labelled "Not sent", above the reason and
/// Retry its row draws under the bubble.
struct MessageStatusIcon: View {
  @Environment(\.nyxTheme) private var theme
  let status: MessageStatus

  /// The glyph and the key of its spoken label for `status`, or nil when nothing is drawn.
  static func appearance(_ status: MessageStatus) -> (icon: NyxIcon, labelKey: L10nKey)? {
    switch status {
    // A scheduled message draws its own "Sends at" row (`ScheduledMeta`), not a mark
    case .sending, .sent, .delivered, .read, .scheduled: nil
    case .failed: (.alertTriangle, .chatMessageStatusFailed)
    }
  }

  var body: some View {
    if let appearance = Self.appearance(status) {
      NyxIconView(
        icon: appearance.icon, size: NyxDimensions.statusIconSize,
        label: L10n.string(appearance.labelKey)
      )
      .foregroundStyle(theme.colors.errorText)
    }
  }
}

/// The "tap to retry" line under a message that failed to send.
///
/// A named control rather than a tap anywhere on the bubble: a resend hidden behind a long body of
/// text announces nothing, and a screen reader would have to guess that the message is even
/// actionable. Sized to the minimum touch target even though the label is small.
private struct RetryAffordance: View {
  @Environment(\.nyxTheme) private var theme
  let onRetryClick: () -> Void

  var body: some View {
    Button(action: onRetryClick) {
      HStack(spacing: NyxDimensions.messageRowSpacing) {
        // The label beside it already names the action
        NyxIconView(icon: .alertTriangle, size: NyxDimensions.statusIconSize)
        Text(L10n.string(.chatMessageRetry))
          .nyxTextStyle(NyxTypography.bodySmall)
      }
      .foregroundStyle(theme.colors.errorText)
      .padding(.horizontal, NyxDimensions.spacingXSmall)
      .frame(minWidth: NyxDimensions.minTouchTarget, minHeight: NyxDimensions.minTouchTarget)
      .contentShape(Rectangle())
    }
    .buttonStyle(NyxPressStyle())
    .accessibilityHint(L10n.string(.chatMessageRetryAction))
  }
}

/// A line about the chat itself between messages, such as a change of the disappearing-messages
/// timer: centred small text with no bubble and no lock, which belongs to the encryption notice
/// alone.
///
/// A line that tells of a message, such as a pin, goes to that message when tapped.
struct SystemLineItem: View {
  let text: String
  var onTap: (() -> Void)?

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    let line = Text(text)
      .nyxTextStyle(NyxTypography.bodySmall)
      .foregroundStyle(theme.colorScheme.onSurface.copy(alpha: MessageItemDefaults.metaAlpha))
      .multilineTextAlignment(.center)
      .frame(maxWidth: .infinity)
      .padding(.horizontal, NyxDimensions.messageSystemHorizontalPadding)
      .padding(.vertical, NyxDimensions.spacingMedium)
    if let onTap {
      Button(action: onTap) { line }.buttonStyle(NyxPressStyle())
    } else {
      line
    }
  }
}

/// The encryption notice the conversation opens with: a lock and the system message's text on a
/// faint rounded plate.
///
/// The lock is decorative, as Android's inline lock has no content description: VoiceOver reads
/// the message alone (`accessibilityLabel(_:)`), not the symbol's name.
struct SystemMessageItem: View {
  let message: String

  @Environment(\.nyxTheme) private var theme
  @Environment(\.displayScale) private var displayScale

  /// What VoiceOver reads for the notice of `message`: its text, without the lock.
  static func accessibilityLabel(_ message: String) -> String { message }

  var body: some View {
    let tint = theme.colorScheme.onSurface.copy(alpha: MessageItemDefaults.metaAlpha)
    // The lock sits inline, before the first word, as Compose's inline content places it. An image
    // inside a Text is read aloud, so the label replaces the whole text
    let lock = NyxIcon.lock.inlineImage(size: NyxDimensions.iconSizeInline, scale: displayScale)
    Text("\(lock) \(message)")
      .accessibilityLabel(Self.accessibilityLabel(message))
      .nyxTextStyle(NyxTypography.bodySmall)
      .foregroundStyle(tint)
      .multilineTextAlignment(.center)
      .padding(.horizontal, NyxDimensions.messageSystemHorizontalPadding)
      .padding(.vertical, NyxDimensions.spacingMedium)
      .frame(maxWidth: .infinity)
      .background(
        MessageItemDefaults.otherBubbleFill(
          onSurface: theme.colorScheme.onSurface, over: theme.colors.background),
        in: RoundedRectangle(cornerRadius: NyxDimensions.cornerRadiusXLarge, style: .circular)
      )
      .padding(.horizontal, NyxDimensions.contentPaddingHorizontal)
  }
}

/// A date between the messages of two days. `date` is a key from `formatMessageDate`: one of the
/// relative-day keys, or an already formatted absolute date.
struct DateSeparator: View {
  let date: String

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    let plate = theme.colors.content.copy(alpha: 0.05).compositeOver(theme.colors.background)
    return Text(dateSeparatorLabel(date))
      .nyxTextStyle(NyxTypography.bodySmall)
      .foregroundStyle(theme.colorScheme.onSurface.copy(alpha: MessageItemDefaults.metaAlpha))
      .padding(.horizontal, NyxDimensions.spacingSmall + NyxDimensions.spacingXSmall)
      .padding(.vertical, NyxDimensions.spacingXSmall)
      .background(plate.color, in: Capsule())
      .overlay {
        Capsule().strokeBorder(
          MessageItemDefaults.solid(theme.colors.glassRim, over: plate),
          lineWidth: NyxDimensions.borderWidthThin)
      }
      .frame(maxWidth: .infinity)
      .padding(.vertical, NyxDimensions.messageGroupSpacing)
  }
}

#Preview("Message rows") {
  VStack(spacing: NyxDimensions.messageRowSpacing) {
    DateSeparator(date: todayKey)
    SystemMessageItem(message: L10n.string(.chatEncryptionNotice))
    OtherMessageRow(
      content: "Are you around this afternoon?", time: "14:02", startsRun: true,
      senderName: "Alice", showSenderName: true)
    OtherMessageRow(
      content: "Or tomorrow morning.", time: "14:02", startsRun: false, senderName: "Alice")
    OwnMessageRow(content: "Tomorrow works.", time: "14:05", status: .sent, startsRun: true)
    OwnMessageRow(content: "Still there?", time: "14:06", status: .failed, startsRun: false)
  }
  .frame(maxHeight: .infinity)
  .background(NyxPalette.dark.background.color)
  .nyxTheme()
}
