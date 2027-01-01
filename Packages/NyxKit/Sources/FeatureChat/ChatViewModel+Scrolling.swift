import AVFoundation
import Foundation
import NyxDesignSystem
import NyxDomain
import NyxFoundation
import NyxL10n
import NyxProtocol
import Observation

/// Scrolling, reading, retrying and the attachment actions of a message.
extension ChatViewModel {
  /// Sets the message to scroll to. The screen scrolls to it and then clears the target. With
  /// `repeatable` the target is a new jump even when the screen has scrolled to this message
  /// before: a tap on a quote can name the same original again and again.
  public func setScrollToMessage(_ messageId: String, repeatable: Bool = false) {
    if repeatable { state.scrollJumpTicket += 1 }
    state.scrollToMessageId = messageId
  }

  /// Clears the scroll target once the screen has scrolled.
  public func clearScrollToMessage() {
    state.scrollToMessageId = nil
  }

  /// Drops the jump that is waiting for its window, if any, and makes this call's ticket the only
  /// one that counts.
  ///
  /// - Returns: the new ticket.
  @discardableResult
  func cancelPendingJump() -> Int {
    jumpTicket += 1
    jumpJob?.cancel()
    jumpJob = nil
    jumpArrival?.finish(found: false)
    jumpArrival = nil
    return jumpTicket
  }

  /// Scrolls to `messageId` wherever it sits in the history: a link into the chat, or a message
  /// search.
  ///
  /// A message inside the window is the scroll target at once. An older one is first counted (the
  /// messages newer than it), the window is grown to hold it with `jumpContext` to spare, and the
  /// target is set when the window has landed. A message that is gone leaves the list where it is.
  ///
  /// A jump the screen repeats on its own, as it re-appears, is dropped by the list once it has
  /// scrolled to the message. A `repeatable` one, which the user asks for with each tap, scrolls
  /// again.
  public func jumpToMessage(_ messageId: String, repeatable: Bool = false) {
    // Only the latest jump counts: an earlier one still waiting must not scroll, or clear the
    // mark, after it
    let ticket = cancelPendingJump()
    if state.messages.contains(where: { $0.id == messageId }) {
      state.isJumping = false
      setScrollToMessage(messageId, repeatable: repeatable)
      return
    }
    jumpJob = launchWithErrorHandling { [self] in
      state.isJumping = true
      defer {
        if ticket == jumpTicket { state.isJumping = false }
      }
      let position: Int?
      do {
        position = try await getChatMessagesUseCase.positionOf(
          conversationId: conversationId, messageId: messageId)
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        log.error("Failed to locate a message: \(errorTypeName(error))")
        return
      }
      guard let position, ticket == jumpTicket else { return }
      growWindow(to: Self.windowRows(toHold: position))
      let landed = await waitForWindow(holding: messageId)
      if landed, ticket == jumpTicket, !Task.isCancelled {
        setScrollToMessage(messageId, repeatable: repeatable)
      }
    }
  }

  /// The window size, a whole number of pages, that holds the message `position` newer ones in
  /// from the latest, with `jumpContext` rows to spare.
  private static func windowRows(toHold position: Int) -> Int {
    (position + 1 + jumpContext + windowPage - 1) / windowPage * windowPage
  }

  /// Waits until the window shows `messageId`, at most `jumpTimeout`, and says whether it did.
  private func waitForWindow(holding messageId: String) async -> Bool {
    let arrival = WindowArrival(target: messageId)
    jumpArrival = arrival
    arrival.windowChanged(to: state.messages)
    let clock = clock
    let timeout = Task { @MainActor in
      guard (try? await clock.sleep(for: Self.jumpTimeout)) != nil else { return }
      arrival.finish(found: false)
    }
    let landed = await arrival.wait()
    timeout.cancel()
    if jumpArrival === arrival { jumpArrival = nil }
    return landed
  }

  /// Reads which message is the first unread and how many are, before opening the chat marks
  /// them read. The line is set once the window holds that message; one too far back to hold, or
  /// gone, leaves the chat as it is.
  private func lookUpUnread(ownDid: String) {
    unreadLookup = launchWithErrorHandling { [self] in
      guard
        let anchor = try await getChatMessagesUseCase.unreadAnchor(
          conversationId: conversationId, currentUserId: ownDid)
      else { return }
      if state.messages.contains(where: { $0.id == anchor.firstMessageId }) {
        state.unreadAnchor = anchor
        return
      }
      // Not awaited: the window lands through the stream that asked, and marking read waits only
      // for the lookup above
      launchWithErrorHandling { [self] in
        isHoldingUnread = true
        defer { isHoldingUnread = false }
        if try await holdForUnread(anchor.firstMessageId) { state.unreadAnchor = anchor }
      }
    }
  }

  /// Grows the window, by no more than `unreadWindowMax` rows, until it holds `messageId`, without
  /// scrolling to it; false when it could not be held.
  private func holdForUnread(_ messageId: String) async throws -> Bool {
    guard
      let position = try await getChatMessagesUseCase.positionOf(
        conversationId: conversationId, messageId: messageId)
    else { return false }
    let rows = Self.windowRows(toHold: position)
    guard rows <= Self.unreadWindowMax else { return false }
    growWindow(to: rows)
    return await waitForWindow(holding: messageId)
  }

  /// Asks for the page of messages before the oldest one held. Does nothing at the start of the
  /// history, and while a page is already on its way, so a scroll asking again and again loads one
  /// page at a time.
  public func loadOlder() {
    guard state.hasOlderMessages, !state.isLoadingOlder else { return }
    growWindow(to: windowLimit + Self.windowPage)
  }

  /// The user is back at the newest message: the window goes back to its first size, so a long
  /// scroll through the history does not leave every page it loaded to be rebuilt on each change.
  /// Not while a load, a jump, a search or an edit is under way, or a scroll target is pending,
  /// which still need what is loaded.
  public func onAtLatest() {
    guard windowLimit > Self.windowPage else { return }
    guard !state.isLoadingOlder, !state.isJumping, !state.isSearching, !state.isEditing,
      !isHoldingUnread, state.scrollToMessageId == nil
    else { return }
    windowLimit = Self.windowPage
    observeChatData()
  }

  /// Holds `limit` messages from now on, reading the window again; nothing for a limit the window
  /// already has.
  private func growWindow(to limit: Int) {
    guard limit > windowLimit else { return }
    state.isLoadingOlder = true
    windowLimit = limit
    observeChatData()
  }

  /// Marks the other side's messages read now that the user is looking at them.
  ///
  /// `Message.senderId` is a DID, so the only thing it can be compared against is our own DID in
  /// this conversation. Comparing it against `User.id`, a local `user_<timestamp>` that matches no
  /// DID at all, kept everything, and flipped every message we had ever sent to READ the moment
  /// the chat opened.
  ///
  /// Messages already marked read are skipped too: this runs on every value of the messages
  /// stream, and writing the window again on each new arrival is pure churn.
  func markUnreadMessagesAsRead(_ messages: [Message]) {
    // Without our DID there is no way to tell our messages from theirs, and marking the wrong ones
    // is the bug this guard exists to prevent. Skip until the conversation has loaded.
    guard let ownDid = state.currentUserDid else { return }
    guard screenVisible else { return }

    let unreadMessageIds =
      messages
      .filter { !KotlinText.equals($0.senderId, ownDid) && $0.status != .read }
      .map(\.id)

    // The window holds the newest messages only. Opening the chat marks the whole conversation
    // read, as it did when the chat held all of it, so older unread messages count too: the
    // conversation's count says more is unread than the window shows
    let unreadCount = state.conversation?.unreadCount ?? 0
    let wholeConversation = state.hasOlderMessages && unreadCount > unreadMessageIds.count
    // A chat the user marked unread by hand is read by opening it: marking the conversation read
    // clears that mark. One that is empty here may hold unread messages on another device, which
    // nobody has seen
    let markedUnread = state.conversation?.markedUnread == true && !messages.isEmpty
    let hasUnread = !unreadMessageIds.isEmpty || wholeConversation
    if !hasLookedForUnread && !messages.isEmpty {
      hasLookedForUnread = true
      if hasUnread { lookUpUnread(ownDid: ownDid) }
    }
    // A count with no unread message behind it is counted again: marking no messages does that,
    // and tells no other device
    if !hasUnread && !markedUnread && unreadCount == 0 { return }

    launchWithErrorHandling { [self] in
      // What is unread is read before it is marked read
      await unreadLookup?.value
      try await markMessagesAsReadUseCase(
        MarkMessagesAsReadParams(
          conversationId: conversationId, messageIds: unreadMessageIds,
          wholeConversation: wholeConversation || markedUnread))
    }
  }

  /// Sends again a message that failed, from the "tap to retry" affordance on its row.
  ///
  /// A failed retry raises nothing: the row already renders the message's own status, which the
  /// resend drives from SENDING back to FAILED through the messages stream, so the outcome is
  /// visible exactly where the user tapped. The log line is for diagnosis only. Nothing is retried
  /// where `ChatUiState.canRetrySend` is false.
  public func onRetryMessage(_ messageId: String) {
    guard !KotlinText.isBlank(messageId), state.canRetrySend else { return }

    launchWithErrorHandling { [self] in
      if case .failure(let error) = try await resendMessageUseCase(messageId) {
        log.warning("Retry did not deliver the message: \(errorTypeName(error))")
      }
    }
  }

  /// A tap on an attachment tile, or on the control inside it or under its bubble
  /// (`docs/protocols/attachments.md`, "On the device"). Each action goes to the layer that owns
  /// it: a download and its stop to the transfer layer, a cancel or a retry to the message's send,
  /// a voice note to the one player of this chat, an image or a video to the viewer screen, and the
  /// export menu to `attachmentExport`.
  public func onAttachmentAction(_ item: AttachmentUi, _ action: AttachmentAction) {
    switch action {
    case .download: downloadAttachment(item.id)
    case .cancelDownload: cancelAttachmentDownload(item.id)
    case .cancel: cancelAttachmentMessage(item.messageId)
    case .retry: onRetryMessage(item.messageId)
    case .open: openAttachment(item.id)
    case .play:
      voicePlayback.toggle(attachmentId: item.id, kind: .voice, durationMs: item.durationMs)
    case .export: attachmentExport.open(item)
    }
  }

  /// A tap or a drag on a voice note's track: `fraction` (0 to 1) of the way through it.
  public func onVoiceSeek(_ item: AttachmentUi, _ fraction: Float) {
    voicePlayback.seekTo(
      attachmentId: item.id, kind: .voice, durationMs: item.durationMs, fraction: fraction)
  }

  /// A tap on the speed chip of the voice note that is open: the next speed, for it and the notes
  /// after it.
  public func onVoiceSpeedCycle() {
    voicePlayback.cycleSpeed()
  }

  /// Remembers the speed the user chose, for the next session; a store that refuses it is logged
  /// by its type and costs only the memory.
  func storeSpeed(_ speed: Float) {
    do {
      try setPlaybackSpeedUseCase(speed)
    } catch {
      log.warning("Playback speed not stored: \(errorTypeName(error))")
    }
  }

  /// Fetches a received item the automatic downloads left alone. The bubble follows the
  /// item's own state through the messages stream, so a refusal (the item is already here, or
  /// gone) changes nothing and raises nothing: the tile shows what the row says. A download with no
  /// connection raises the banner that says it needs one.
  private func downloadAttachment(_ attachmentId: String) {
    guard !KotlinText.isBlank(attachmentId) else { return }
    launchWithErrorHandling(showGlobalBanner: true) { [self] in
      if !(try await downloadAttachmentUseCase(DownloadAttachmentParams(attachmentId: attachmentId)))
      {
        log.debug("Attachment not handed to the download job")
      }
    }
  }

  /// Stops a received item's download where it is, from the control on its ring. What
  /// landed is kept, and the tile goes back to Download through the messages stream; an item that
  /// settled meanwhile is refused and the tile shows what the row says.
  private func cancelAttachmentDownload(_ attachmentId: String) {
    guard !KotlinText.isBlank(attachmentId) else { return }
    launchWithErrorHandling { [self] in
      if !(try await cancelAttachmentDownloadUseCase(attachmentId)) {
        log.debug("Attachment download not stopped: no longer downloading")
      }
    }
  }

  /// Stops sending one of our attachment messages and deletes it, blobs first. A
  /// message whose descriptor already left is beyond cancelling; the bubble stays as it is.
  private func cancelAttachmentMessage(_ messageId: String) {
    guard !KotlinText.isBlank(messageId) else { return }
    launchWithErrorHandling { [self] in
      if !(try await cancelAttachmentSendUseCase(messageId)) {
        log.debug("Attachment message not cancelled: already sent or gone")
      }
    }
  }

  /// A tap on the placeholder of a received view-once photo or video: the viewer opens on its item.
  public func onViewOnceOpen(_ attachmentId: String) { openAttachment(attachmentId) }

  /// Opens the viewer on an image or a video of this conversation.
  private func openAttachment(_ attachmentId: String) {
    guard !KotlinText.isBlank(attachmentId), !KotlinText.isBlank(conversationId) else { return }
    eventSource.send(
      .openAttachmentViewer(conversationId: conversationId, attachmentId: attachmentId))
  }

  /// Retries loading the chat data after it failed. Android sets both loading flags on every
  /// read and its `stateIn` hands the collector the empty first value again, so a retry starts
  /// over like the first load, also when the chat had shown data before the stream failed.
  public func retryLoading() {
    hasChatData = false
    loadChatData()
  }

  /// Clears the error state.
  public func clearChatError() {
    state.error = nil
    clearError()
  }
}
