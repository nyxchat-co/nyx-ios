import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI

/// The scroll behaviour of the message list: `ChatScreen.kt`'s constants.
enum ChatListScrolling {
  /// `SCROLL_HIGHLIGHT_DURATION_MS`: how long a message stays marked after search scrolls the
  /// list to it.
  static let highlightDuration = Duration.milliseconds(1_500)
  /// `SCROLL_HIGHLIGHT_FADE_MS`: the fade as the mark appears and again as it clears.
  static let highlightFade = 0.3
  /// `SCROLL_HIGHLIGHT_ALPHA`: the strength of the highlight wash over the message row.
  static let highlightAlpha: Float = 0.15
  /// `FOLLOW_LATEST_ANCHOR_INDEX`: how far from the newest row the list may be and still follow a
  /// newly arrived message. Two rows of slack, because a message that lands while the user sits at
  /// the bottom pushes their anchor row from the newest to the second before this is read.
  static let followLatestAnchorIndex = 2

  /// What the list does with the search result it has been sent to.
  enum TargetAction: Equatable {
    /// Leave the list and the target as they are: there is no target, or its row may still load.
    case wait
    /// Scroll to the row, mark it for `highlightDuration`, then drop the target.
    case scroll
    /// Drop the mark and the target without moving the list.
    case drop
  }

  /// A target the list has acted on: the message, and the jump that asked for it
  /// (`ChatUiState.scrollJumpTicket`).
  struct HandledTarget: Equatable {
    let id: String
    let ticket: Int
  }

  /// What the list does with `target`, the search result in the state, given `ticket`, the jump
  /// that set it, `handled`, the last target it acted on, whether a row holds `target`, and
  /// whether loading has settled.
  ///
  /// A target already acted on is dropped rather than kept. It is the same target only while its
  /// jump is the same one: a new jump to the message the list has scrolled to already (a second
  /// tap on a quote) is acted on again. It comes back while the list lives on:
  /// the screen hands it to the view model again each time it re-appears from under a pushed
  /// screen, a push can cut its highlight short, and its message can be deleted while it is
  /// marked. Kept, it would stop the list following new messages, our own included, for as long
  /// as the screen lives. A target can also point at a message this conversation no longer holds.
  /// The view model sets the target once the window holds its message (`jumpToMessage`), so once
  /// loading settles a miss is final, and the target is dropped rather than left stuck on a row
  /// that is not there.
  static func targetAction(
    target: String?, ticket: Int, handled: HandledTarget?, isFound: Bool, isReady: Bool
  ) -> TargetAction {
    guard let target else { return .wait }
    if let handled, handled.ticket == ticket, KotlinText.equals(handled.id, target) {
      return .drop
    }
    if isFound { return .scroll }
    return isReady ? .drop : .wait
  }

  /// The index of `messageId`'s row in `rows`, newest first, or nil when no row holds it.
  static func targetIndex(_ rows: [ChatRow], messageId: String?) -> Int? {
    guard let messageId else { return nil }
    return rows.firstIndex {
      if case .message(let row) = $0 { return KotlinText.equals(row.id, messageId) }
      return false
    }
  }

  /// The newest message row of `rows`, the one a new message replaces.
  static func newestMessageRow(_ rows: [ChatRow]) -> ChatRow.MessageRow? {
    for row in rows {
      if case .message(let message) = row { return message }
    }
    return nil
  }

  /// Whether the list follows a new newest row: always for our own message, since sending is an
  /// explicit request to be at the bottom; for someone else's only while the user was standing
  /// there already, the nearest row on screen within `followLatestAnchorIndex` of the newest.
  static func followsLatest(newestIsOwn: Bool, nearestVisibleIndex: Int?) -> Bool {
    if newestIsOwn { return true }
    guard let nearestVisibleIndex else { return false }
    return nearestVisibleIndex <= followLatestAnchorIndex
  }
}

/// The rows of the conversation, newest at the bottom, and its scrolling: Android's
/// `MessagesContent` with the scroll effects of `ChatScreen`.
///
/// The rows come from `buildChatRows`, newest first, as Android's `reverseLayout` list holds them,
/// and `ChatRowViewport` draws them in reverse with the scroll view anchored at the bottom. The
/// list holds the newest messages only: near the oldest row it asks for the page before it
/// (`onLoadOlder`), and back at the newest it lets the pages it loaded go (`onAtLatest`). Away from
/// the newest message a button takes the user back, with the count of messages that arrived
/// meanwhile.
struct ChatMessageList: View {
  let state: ChatUiState
  /// The reactions under each message, by its id, a tap on one of its chips with the message id
  /// and the emoji, and the long press on a chip, with the message id, which names who reacted.
  let reactions: [String: ReactionStripUi]
  let onReactionClick: (String, String) -> Void
  /// A double tap on a bubble, with the message id; nil when the setting is Off, so no tap is
  /// watched for.
  let onDoubleTap: ((String) -> Void)?
  let onShowReactors: (String, String?) -> Void
  let onRetryMessage: (String) -> Void
  let onScrollTargetHandled: () -> Void
  let onAttachmentAction: (AttachmentUi, AttachmentAction) -> Void
  let onVoiceSeek: (AttachmentUi, Float) -> Void
  let onVoiceSpeedCycle: () -> Void
  /// A tap on the placeholder of a view-once photo or video, with its item's id.
  let onOpenViewOnce: (String) -> Void
  let onLoadOlder: () -> Void
  let onAtLatest: () -> Void
  let onReply: (String) -> Void
  /// A tap on a quote, with the id of the original it names.
  let onQuoteClick: (String) -> Void
  /// A tap on a link in a text or on a preview card, with the address to open.
  let onLinkClick: (String) -> Void
  /// The copy of a link in a text.
  let onLinkCopy: (String) -> Void
  /// A tap on a scheduled bubble, with its message id.
  let onScheduledClick: (String) -> Void
  /// The message selection, or nil where the chat has none.
  var selection: MessageSelectionViewModel?
  /// The calls with this contact, drawn among the messages by their start time.
  var calls: [CallLogEntry] = []
  /// A group's calls, drawn the same way, the one of them that is on and a tap on its row.
  var groupCalls: [GroupCall] = []
  var liveCallID: String?
  var onJoinCall: (String) -> Void = { _ in }
  /// The local ids of the pinned messages, and a tap on the line that tells of a pin, with the
  /// id of the message it names.
  var pinnedIds: Set<String> = []
  var onPinnedLineClick: (String) -> Void = { _ in }

  @State private var highlightedMessageId: String?
  /// Which target has already been acted on, so a message arriving mid-read does not yank the list
  /// back to the search result.
  @State private var handledScrollTarget: ChatListScrolling.HandledTarget?
  /// The rows on screen, which tell whether the user stands at the bottom. Never drawn from.
  @State private var scroll = ChatScrollHandle()
  /// Whether the list is scrolled away from the newest message, and what arrived meanwhile.
  @State private var isAwayFromLatest = false
  @State private var listWidth: CGFloat = 0
  @State private var arrivals = ArrivalTally()
  /// The date of the topmost message, in a pill while the user scrolls.
  @State private var floatingDate = FloatingDatePillState()
  /// Whether the list has been opened at the "new messages" line, which it does once.
  @State private var openedAtUnread = false
  /// Moves when a message runs out of time, so the rows are built again without it: a message
  /// past its time stays stored until the sweep takes it, and one that waited to go out does so
  /// for long.
  @State private var expiryTick = 0

  @Environment(\.nyxTheme) private var theme

  /// Air between the jump-to-latest button and the composer, 8 dp.
  private static let jumpButtonGap: CGFloat = .ui(8)

  /// Air between the jump-to-latest button and the edge of the screen, 16 dp.
  private static let jumpButtonEdge: CGFloat = .ui(16)

  var body: some View {
    let nowMillis = Int64(Date().timeIntervalSince1970 * 1_000)
    let nextExpiry = state.sortedMessages.compactMap(\.expiresAt).filter { $0 > nowMillis }.min()
    let rows = buildChatRows(
      messages: state.sortedMessages, currentUserDid: state.currentUserDid,
      sendFailures: state.attachmentSendFailures, canExport: state.canExportAttachments,
      isWhistle: state.isWhistle, olderQuoted: state.olderQuoted,
      showsEncryptionNotice: state.showsEncryptionNotice, unreadAnchor: state.unreadAnchor,
      mentionableDids: state.mentionableDids,
      hidingExpiredAt: nowMillis, calls: calls, groupCalls: groupCalls, liveCallID: liveCallID,
      hasOlderMessages: state.hasOlderMessages)
    let scrollTargetId = state.scrollToMessageId
    let scrollTicket = state.scrollJumpTicket
    let targetIndex = ChatListScrolling.targetIndex(rows, messageId: scrollTargetId)
    let newest = ChatListScrolling.newestMessageRow(rows)
    let unreadIndex = rows.firstIndex { $0.key == ChatRow.unreadDividerKey }

    ChatRowViewport(
      rows: rows, spacing: NyxDimensions.messageRowSpacing,
      verticalPadding: NyxDimensions.chatListTopPadding, holdsPlace: !state.isJumping,
      followsNewest: !isAwayFromLatest, handle: scroll,
      onSample: { range, rowCount in sampled(range, rowCount: rowCount) },
      scrollActivity: floatingDate.controller,
      content: rowView
    )
    .task(id: ExpiryWake(next: nextExpiry, tick: expiryTick)) {
      guard let nextExpiry else { return }
      while !Task.isCancelled {
        let remaining = nextExpiry - Int64(Date().timeIntervalSince1970 * 1_000)
        if remaining <= 0 { break }
        try? await Task.sleep(for: .milliseconds(min(remaining, 30_000)))
      }
      if !Task.isCancelled { expiryTick += 1 }
    }
    .onGeometryChange(for: CGFloat.self, of: { $0.size.width }) { listWidth = $0 }
    // Worked out from the list, not the row: a row the selection mode shifts sideways keeps its
    // bubble's width
    .environment(
      \.textBubbleListMaxWidth,
      listWidth > 0
        ? textBubbleMaxWidth(rowWidth: listWidth - 2 * NyxDimensions.contentPaddingHorizontal) : nil
    )
    .overlay(alignment: .top) { topIndicators }
    .overlay(alignment: .top) {
      FloatingDatePill(state: floatingDate)
        .padding(.top, NyxDimensions.spacingMedium)
    }
    .overlay(alignment: .bottomTrailing) {
      // The padding sits outside the conditional, so only the button itself is scaled in and out
      // and it neither slides nor drifts
      Group {
        if isAwayFromLatest && !state.isSearching {
          JumpToLatestButton(unseenCount: arrivals.unseenCount) {
            guard let newestKey = rows.first?.key else { return }
            withAnimation { scroll.scrollTo(newestKey, anchor: .bottom) }
          }
          .transition(JumpToLatestButton.transition)
        }
      }
      .padding(.trailing, Self.jumpButtonEdge)
      .padding(.bottom, Self.jumpButtonGap)
    }
    .animation(.easeInOut(duration: 0.2), value: isAwayFromLatest)
    .onAppear {
      arrivals.rowsChanged(rows, firstVisibleIndex: 0, isAway: false)
      floatingDate.rows = rows
    }
    .onChange(of: rows) { _, rows in
      floatingDate.rows = rows
      // What was on screen when the list first loaded is history, not an arrival
      arrivals.rowsChanged(
        rows, firstVisibleIndex: scroll.visibleRange?.first ?? 0, isAway: isAwayFromLatest)
    }
    .task(id: unreadIndex != nil) {
      guard !openedAtUnread, let unreadIndex else { return }
      openedAtUnread = true
      guard scrollTargetId == nil else { return }
      scroll.scrollTo(rows[min(unreadIndex + 1, rows.count - 1)].key, anchor: .top)
    }
    .task(
      id: ScrollTarget(
        id: scrollTargetId, ticket: scrollTicket, isFound: targetIndex != nil,
        isReady: state.isReady)
    ) {
      guard let target = scrollTargetId else { return }
      let handled = ChatListScrolling.HandledTarget(id: target, ticket: scrollTicket)

      switch ChatListScrolling.targetAction(
        target: target, ticket: scrollTicket, handled: handledScrollTarget,
        isFound: targetIndex != nil,
        isReady: state.isReady)
      {
      case .wait:
        return

      case .drop:
        highlightedMessageId = nil
        handledScrollTarget = handled
        onScrollTargetHandled()

      case .scroll:
        handledScrollTarget = handled
        if let targetIndex {
          withAnimation { scroll.scrollTo(rows[targetIndex].key, anchor: .center) }
        }
        highlightedMessageId = target
        do {
          try await Task.sleep(for: ChatListScrolling.highlightDuration)
        } catch {
          // Cut short: the chat left the screen, or the target changed. The mark goes unless a
          // newer target holds it; the target stays for the next run, which drops it as one
          // already acted on, so a newer target is never cleared from here.
          if highlightedMessageId == target { highlightedMessageId = nil }
          return
        }
        highlightedMessageId = nil
        onScrollTargetHandled()
      }
    }
    // Follow the conversation as it grows. Anyone reading further back is left alone, a jump to a
    // message owns the scroll position until it has been handled, and a search parks the list on a
    // match, which a message arriving must not pull it away from.
    .onChange(of: newest?.key) { _, newestKey in
      guard let newestKey, scrollTargetId == nil, !state.isSearching else { return }
      if ChatListScrolling.followsLatest(
        newestIsOwn: newest?.isOwn == true,
        nearestVisibleIndex: scroll.visibleRange?.first)
      {
        withAnimation { scroll.scrollTo(newestKey, anchor: .bottom) }
      }
    }
  }

  /// What is looked at ten times a second as the list scrolls: whether it is away from the newest
  /// message, and whether it is near the oldest one held.
  private func sampled(_ range: ChatListWindowing.VisibleRange?, rowCount: Int) {
    floatingDate.sampled(range)
    let isAway = ChatListWindowing.isAwayFromLatest(range)
    if isAway != isAwayFromLatest {
      isAwayFromLatest = isAway
      if !isAway {
        arrivals.backAtLatest()
        // Back at the newest message: the pages loaded on the way are let go
        onAtLatest()
      }
    }
    if ChatListWindowing.shouldLoadOlder(range, rowCount: rowCount) { onLoadOlder() }
  }

  /// The bar of a jump on its way to an old message, and the spinner of a page being loaded, over
  /// the top of the list so neither moves a row.
  @ViewBuilder
  private var topIndicators: some View {
    VStack(spacing: 0) {
      if state.isJumping {
        ProgressView()
          .progressViewStyle(.linear)
          .tint(theme.colors.content.color)
      }
      if state.isLoadingOlder {
        ProgressView()
          .tint(theme.colors.content.color)
          .padding(.vertical, NyxDimensions.paddingSmall)
      }
    }
    .frame(maxWidth: .infinity)
  }

  @ViewBuilder
  private func rowView(_ row: ChatRow) -> some View {
    switch row {
    case .message(let message):
      messageRow(message)

    case .date(let date):
      DateSeparator(date: date.date)

    case .call(let call):
      CallRowView(row: call, time: formatMessageTime(call.timestamp)) { onJoinCall(call.id) }

    case .system(let system):
      if let line = system.line {
        let by = line.byDid.flatMap { state.senderNameFor($0) }
        let member: String? = {
          if case .memberChanged(_, let memberDid, _) = line {
            return state.senderNameFor(memberDid)
          }
          return nil
        }()
        let pinned: String? = {
          switch line {
          case .pinned(let messageId, _), .unpinned(let messageId, _): return messageId
          default: return nil
          }
        }()
        SystemLineItem(
          text: SystemLineText.of(line, byName: by, byOwn: system.byOwn, memberName: member),
          onTap: pinned.map { id in { onPinnedLineClick(id) } })
      } else {
        SystemMessageItem(message: system.content)
      }

    case .unreadDivider(let count):
      SystemLineItem(text: L10n.plural(.chatNewMessagesDivider, count: count))

    case .encryptionNotice:
      SystemMessageItem(message: L10n.string(.chatEncryptionNotice))
    }
  }

  @ViewBuilder
  private func messageRow(_ message: ChatRow.MessageRow) -> some View {
    // Fades out on its own once the target is dropped, so the message the user was sent to
    // stands out without staying marked forever
    let highlight =
      KotlinText.equals(message.id, highlightedMessageId ?? "") && highlightedMessageId != nil
      ? theme.colors.content.copy(alpha: ChatListScrolling.highlightAlpha).color
      : Color.clear
    // Only the row holding the playing voice note reads the playback state
    let playback = state.voicePlayback.flatMap { playing in
      message.media?.items.contains { KotlinText.equals($0.id, playing.attachmentId) } == true
        ? playing : nil
    }

    let unknownLabel = L10n.string(.chatUnknownUser)
    let quoteAuthor = message.quote.map { quoteAuthorOf($0, state: state) }
    let quoteTap: () -> Void = {
      if let quote = message.quote { onQuoteClick(quote.targetId) }
    }
    let isCurrentSearchMatch =
      state.currentSearchMatchId.map { KotlinText.equals($0, message.id) } ?? false
    // A text row is one element for VoiceOver; a bubble that keeps its tiles, a quote that can
    // be tapped or a link preview card, which is a button, separately focusable gets its action
    // on a node of its own
    let mergesDescendants =
      message.media == nil && message.quote?.available != true && message.preview == nil
      && message.viewOnce?.stage != .toOpen

    let selecting = selection?.state.isSelecting == true
    let bubble = Group {
      if message.isOwn {
        OwnMessageRow(
          content: message.content, time: message.time, status: message.status,
          startsRun: message.startsRun, endsRun: message.endsRun, media: message.media,
          playback: playback,
          quote: message.quote, quoteAuthor: quoteAuthor ?? "", onQuoteClick: quoteTap,
          canRetry: state.canRetrySend, onRetryClick: { onRetryMessage(message.id) },
          onCancelClick: {
            if let item = message.media?.items.first { onAttachmentAction(item, .cancel) }
          },
          onAttachmentAction: onAttachmentAction,
          onVoiceSeek: onVoiceSeek, onVoiceSpeedCycle: onVoiceSpeedCycle,
          searchQuery: state.searchedQuery, isCurrentSearchMatch: isCurrentSearchMatch,
          preview: message.preview, messageId: message.id,
          onLinkClick: onLinkClick, onLinkCopy: onLinkCopy, mentions: message.mentions,
          timed: message.timed, viewOnce: message.viewOnce,
          scheduledAt: message.scheduledAt, onScheduledClick: { onScheduledClick(message.id) },
          reminder: message.reminder,
          edited: message.edited, pinned: pinnedIds.contains(message.id),
          reactions: reactions[message.id],
          onReactionClick: { if !selecting { onReactionClick(message.id, $0) } },
          onShowReactors: state.isGroup && !selecting ? { onShowReactors(message.id, $0) } : nil
        )
        .swipeToReply(
          SwipeToReplyConfiguration(
            enabled: state.canReply && message.scheduledAt == nil
              && !selecting,
            onReply: { onReply(message.id) },
            mergesDescendants: mergesDescendants,
            description: mergesDescendants ? nil : message.time)
        )
        .currentMatchSemantics(isCurrent: isCurrentSearchMatch)
      } else {
        let senderName = state.senderNameFor(message.senderId) ?? unknownLabel
        OtherMessageRow(
          content: message.content, time: message.time,
          // The name is drawn in the bubble of a group's first message of a run; our own bubbles
          // carry none, the end edge is the attribution
          startsRun: message.startsRun, endsRun: message.endsRun,
          senderName: senderName,
          showSenderName: showsSenderName(isGroup: state.isGroup, startsRun: message.startsRun),
          media: message.media, playback: playback,
          quote: message.quote, quoteAuthor: quoteAuthor ?? "", onQuoteClick: quoteTap,
          onAttachmentAction: onAttachmentAction,
          onVoiceSeek: onVoiceSeek, onVoiceSpeedCycle: onVoiceSpeedCycle,
          searchQuery: state.searchedQuery, isCurrentSearchMatch: isCurrentSearchMatch,
          preview: message.preview, messageId: message.id,
          onLinkClick: onLinkClick, onLinkCopy: onLinkCopy, mentions: message.mentions,
          timed: message.timed, viewOnce: message.viewOnce,
          onViewOnceClick: {
            if let id = message.viewOnce?.attachmentId { onOpenViewOnce(id) }
          },
          edited: message.edited, pinned: pinnedIds.contains(message.id),
          reactions: reactions[message.id],
          onReactionClick: { if !selecting { onReactionClick(message.id, $0) } },
          onShowReactors: state.isGroup && !selecting ? { onShowReactors(message.id, $0) } : nil
        )
        .swipeToReply(
          SwipeToReplyConfiguration(
            enabled: state.canReply && !selecting,
            onReply: { onReply(message.id) },
            mergesDescendants: mergesDescendants,
            description: mergesDescendants ? nil : "\(senderName), \(message.time)")
        )
        .currentMatchSemantics(isCurrent: isCurrentSearchMatch)
      }
    }
    // Simultaneous, so a tap on a link or a tile still fires at once and is not held back to see
    // whether a second one follows
    .simultaneousGesture(
      TapGesture(count: 2).onEnded { onDoubleTap?(message.id) },
      isEnabled: !selecting && onDoubleTap != nil
    )
    .background(highlight)
    .animation(.easeInOut(duration: ChatListScrolling.highlightFade), value: highlightedMessageId)
    if let selection, MessageSelectionRules.isSelectable(message) {
      let picked = selection.state.selectedIds.contains { KotlinText.equals($0, message.id) }
      let toggle = { selection.toggle(message.id) }
      let start = { @MainActor @Sendable (attachmentId: String?) in
        selection.start(message.id, attachmentId: attachmentId)
      }
      SelectableMessage(
        selecting: selecting, selected: picked, onStart: start, onToggle: toggle
      ) { bubble }
    } else {
      bubble
    }
  }

  /// What the scroll to a search result waits on: Android's `LaunchedEffect` keys.
  private struct ScrollTarget: Hashable {
    let id: String?
    let ticket: Int
    let isFound: Bool
    let isReady: Bool
  }
}

/// What the wake-up of a chat's expiry timer is keyed on: the next time a message runs out, and
/// how many times the rows were built again for one.
private struct ExpiryWake: Hashable {
  var next: Int64?
  var tick: Int
}
