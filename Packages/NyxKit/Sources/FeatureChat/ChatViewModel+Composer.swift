import AVFoundation
import Foundation
import NyxDesignSystem
import NyxDomain
import NyxFoundation
import NyxL10n
import NyxProtocol
import Observation

/// The composer: edit mode and the link preview of the draft.
extension ChatViewModel {
  /// Puts the composer in edit mode on `messageId`: the field takes the message's text, its link
  /// preview is kept until the link leaves the text, and the draft and the reply the composer held
  /// wait for the mode to end. Ignored where the composer takes nothing, while searching, in edit
  /// mode already, and for a message `EditRules` does not let us edit.
  public func startEdit(_ messageId: String) {
    guard state.canReply,
      let message = state.messages.first(where: { KotlinText.equals($0.id, messageId) }),
      EditRules.canEdit(
        message, in: state.conversation,
        isOwn: isOwnMessage(senderId: message.senderId, currentUserDid: state.currentUserDid))
    else { return }
    draftBeforeEdit = DraftBeforeEdit(
      text: state.messageInput, replyingTo: state.replyingTo,
      replyingToMessageId: state.replyingToMessageId)
    clearLinkPreview()
    let held = message.linkPreview.flatMap {
      LinkPreviewCodec.containsCodeUnits(message.content, $0.url) ? $0 : nil
    }
    state.editing = EditingMessage(messageId: message.id, original: message.content)
    state.messageInput = message.content
    state.mentionDrafts = MentionsCodec.validated(message.mentions, text: message.content)
    state.replyingTo = nil
    state.messageTooLong = false
    state.linkPreviewDraft = held.map { .ready(url: $0.url, preview: $0) }
  }

  /// The edit bar's X: edit mode ends and the draft the composer held comes back.
  public func cancelEdit() {
    endEdit()
  }

  private func endEdit() {
    let before = draftBeforeEdit
    draftBeforeEdit = nil
    guard state.isEditing else { return }
    clearLinkPreview()
    state.editing = nil
    state.messageInput = before?.text ?? ""
    state.replyingTo = before?.replyingTo
    state.replyingToMessageId = before?.replyingToMessageId
    state.messageTooLong = false
    onDraftChangedForLinkPreview(state.messageInput)
  }

  /// Ends edit mode when the message being edited is no longer ours to edit: deleted, expired or
  /// removed while the composer held it. What the composer held before comes back. A message that
  /// is not in the window is looked up by id first, so one that merely scrolled out of it (a new
  /// arrival pushing the oldest row out) keeps its edit.
  func leaveEditIfGone(_ messages: [Message], _ conversation: Conversation?) {
    guard let editing = state.editing else { return }
    let ownDid = conversation?.participants.first(where: \.isCurrentUser)?.userId
    func isStillEditable(_ message: Message?) -> Bool {
      message.map {
        EditRules.canEdit(
          $0, in: conversation, isOwn: isOwnMessage(senderId: $0.senderId, currentUserDid: ownDid))
      } ?? false
    }
    if let inWindow = messages.first(where: { KotlinText.equals($0.id, editing.messageId) }) {
      if !isStillEditable(inWindow) { endEdit() }
      return
    }
    launchWithErrorHandling { [self] in
      let stored = try await getChatMessagesUseCase.message(editing.messageId)
        .flatMap { KotlinText.equals($0.conversationId, conversationId) ? $0 : nil }
      // The mode may have ended, or moved to another message, while the row was being read
      if !isStillEditable(stored), state.editing?.messageId == editing.messageId { endEdit() }
    }
  }

  /// Saves the edit: the text the field holds, trimmed, replaces the message's, with the link
  /// preview that is still in it. Edit mode ends at once, as a send clears the field, and a refusal
  /// (the message stopped being ours to edit since) is told through `transientMessages`. An
  /// unchanged text ends the mode and sends nothing.
  func sendEdit(_ editing: EditingMessage) {
    guard state.canSendMessage else { return }
    let text = KotlinText.trim(state.messageInput)
    guard MessageText.hasText(text) else { return }
    if MessageText.isOverChatBudget(text) {
      messageSource.send(.errorMessageTooLong)
      return
    }
    if KotlinText.equals(text, KotlinText.trim(editing.original)) {
      endEdit()
      return
    }
    let preview = draftLinkPreview(in: text)
    let mentions = MentionDraft.forSending(
      state.mentionDrafts, field: state.messageInput, trimmed: text)
    endEdit()
    launchWithErrorHandling { [self] in
      do {
        switch try await editMessageUseCase(
          EditMessageParams(
            messageId: editing.messageId, text: text, linkPreview: preview, mentions: mentions))
        {
        case .edited, .unchanged: break
        case .invalid: messageSource.send(.errorMessageTooLong)
        case .refused: messageSource.send(.messageEditRefused)
        }
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        log.error("Edit failed: \(errorTypeName(error))")
        messageSource.send(.messageEditRefused)
      }
    }
  }

  public func updateMessageInput(_ text: String) {
    state.messageInput = text
    state.messageTooLong = false
    onDraftChangedForLinkPreview(text)
  }

  /// The member of the list that was tapped: the `@` and what was typed after it become `@Name`,
  /// one token that the message names the member by.
  public func pickMention(_ member: GroupMember) {
    guard let trigger = state.mentionTrigger else { return }
    let picked = MentionDraft.picking(
      member, startingAt: trigger.start, in: state.messageInput, mentions: state.mentionDrafts)
    updateMessageInput(picked.text)
    state.mentionDrafts = picked.mentions
  }

  /// Follows the draft's first https link (`LinkDetector.firstHttpsUrl`). A new link is loaded
  /// after `linkPreviewDebounce` without typing, once per link per draft; a link that leaves the
  /// draft cancels its load and drops its state. Nothing happens in a whistle thread or before the
  /// conversation has loaded, where nothing may be fetched. The use case checks the setting.
  private func onDraftChangedForLinkPreview(_ text: String) {
    guard state.conversation != nil, !state.isWhistle, let url = LinkDetector.firstHttpsUrl(text)
    else {
      clearLinkPreview()
      return
    }
    if let current = state.linkPreviewDraft?.url, KotlinText.equals(current, url) { return }
    linkPreviewJob?.cancel()
    linkPreviewJob = nil
    let key = CodeUnitKey(url)
    if dismissedPreviews.contains(key) {
      state.linkPreviewDraft = .dismissed(url: url)
    } else if let loaded = loadedPreviews[key] {
      state.linkPreviewDraft = loaded.map { .ready(url: url, preview: $0) }
    } else {
      state.linkPreviewDraft = nil
      linkPreviewJob = launchWithErrorHandling { [self] in
        try await clock.sleep(for: Self.linkPreviewDebounce)
        try Task.checkCancellation()
        state.linkPreviewDraft = .loading(url: url)
        let preview: LinkPreview?
        do {
          preview = try await buildLinkPreviewUseCase(
            BuildLinkPreviewUseCase.Params(url: url, isWhistle: state.isWhistle))
          try Task.checkCancellation()
        } catch is CancellationError {
          throw CancellationError()
        } catch {
          // Fixed text: the address and the page's words stay out of the log
          log.warning("Link preview failed: \(errorTypeName(error))")
          loadedPreviews[key] = .some(nil)
          state.linkPreviewDraft = nil
          return
        }
        loadedPreviews[key] = .some(preview)
        state.linkPreviewDraft = preview.map { .ready(url: url, preview: $0) }
      }
    }
  }

  /// The X of the composer's preview: no preview for this link in this draft.
  public func dismissLinkPreview() {
    guard let url = state.linkPreviewDraft?.url else { return }
    linkPreviewJob?.cancel()
    linkPreviewJob = nil
    dismissedPreviews.insert(CodeUnitKey(url))
    state.linkPreviewDraft = .dismissed(url: url)
  }

  /// Forgets the draft's preview, its cache and its dismissals; cancels a load under way.
  func clearLinkPreview() {
    linkPreviewJob?.cancel()
    linkPreviewJob = nil
    loadedPreviews.removeAll()
    dismissedPreviews.removeAll()
    if state.linkPreviewDraft != nil { state.linkPreviewDraft = nil }
  }

  // MARK: Draft of the chat

  /// What the composer holds as the chat's draft: the text and the reply the composer held before
  /// edit mode while one is open. Blank text is no draft, and a reply alone is not kept.
  private var composerDraft: StoredDraft {
    // A chat that is not set up here yet gets its composer later: the draft it holds stays
    if state.chatSetup != nil { return storedDraft }
    let text = draftBeforeEdit?.text ?? state.messageInput
    guard MessageText.hasText(text) else { return StoredDraft() }
    let replyToId =
      if replyRestoring {
        storedDraft.replyToId
      } else if let before = draftBeforeEdit {
        before.replyingTo == nil ? nil : before.replyingToMessageId
      } else {
        state.replyingTo == nil ? nil : state.replyingToMessageId
      }
    return StoredDraft(text: text, replyToId: replyToId)
  }

  /// The field or the reply changed: the draft is written after a pause in typing, and at once
  /// when it is gone (sent or cleared).
  func draftChanged() {
    guard draftRestored else { return }
    let draft = composerDraft
    guard draft != storedDraft else { return }
    draftSaveJob?.cancel()
    draftSaveJob = launchWithErrorHandling { [self] in
      if draft.text != nil {
        try await clock.sleep(for: Self.draftDebounce)
        try Task.checkCancellation()
      }
      // What the composer holds now: the text may have been sent before it was ever stored
      let current = composerDraft
      guard current != storedDraft else { return }
      await write(current)
    }
  }

  /// Writes the draft now: the chat left the screen, or its screen is going for good. Not a job
  /// of the view model, which `clear()` has cancelled by then.
  func flushDraft() {
    draftSaveJob?.cancel()
    draftSaveJob = nil
    guard draftRestored else { return }
    let draft = composerDraft
    guard draft != storedDraft else { return }
    Task { @MainActor [self] in await write(draft) }
  }

  private func write(_ draft: StoredDraft) async {
    storedDraft = draft
    do {
      try await setConversationDraftUseCase(
        conversationId: conversationId, text: draft.text, replyToId: draft.replyToId)
    } catch {
      log.warning("Draft not saved: \(errorTypeName(error))")
    }
  }

  /// Puts the stored draft in the composer, once, as the first row of the chat arrives. Where the
  /// composer is not offered (a closed whistle, a group we left, a blocked contact) the draft is
  /// dropped instead, and so is one that outlives the composer later.
  func restoreDraft() {
    guard state.conversation != nil else { return }
    if !draftRestored {
      draftRestored = true
      storedDraft = StoredDraft(
        text: state.conversation?.draftText, replyToId: state.conversation?.draftReplyToId)
      if state.showsComposer { fillComposerWithDraft() }
    }
    if !state.showsComposer, state.chatSetup == nil, storedDraft.text != nil {
      state.messageInput = ""
      state.replyingTo = nil
      draftChanged()
    }
  }

  private func fillComposerWithDraft() {
    guard let text = storedDraft.text, !MessageText.hasText(state.messageInput) else { return }
    replyRestoring = storedDraft.replyToId != nil
    state.messageInput = text
    onDraftChangedForLinkPreview(text)
    restoreReply()
  }

  /// Follows whether this linked device can write in the chat. A composer that comes back takes
  /// the chat's draft. The first reading is the opening of the chat, which brings up the word on a
  /// chat that is not set up here: the one that only explains once, and the one that offers it
  /// once.
  func followChatSetup() {
    launchWithErrorHandling { [self] in
      var isOpening = true
      for await setup in observeChatSetup(conversationId) {
        try Task.checkCancellation()
        var offered = false
        if setup != nil { offered = await chatAsks?.offersAsk() ?? false }
        try Task.checkCancellation()
        let cameBack = state.chatSetup != nil && setup == nil
        state.chatSetup = setup
        state.chatSetupOffered = offered
        if setup == nil || setup == .settingUp { state.showChatSetup = false }
        if cameBack, draftRestored, state.showsComposer { fillComposerWithDraft() }
        chatSetupKnown()
        if isOpening {
          isOpening = false
          await explainChatSetup(setup, offered: offered)
        }
      }
      // A directory with no answer leaves the chat as any other
      chatSetupKnown()
    }
  }

  /// A chat that waits for a mailbox is only explained where it can be asked for: elsewhere there
  /// is nothing to say yes to. Nothing comes up over another sheet.
  private func explainChatSetup(_ setup: ChatSetup?, offered: Bool) async {
    guard setup == .notSetUp || (setup == .beingSetUp && offered), let chatAsks,
      !(await chatAsks.isShown(conversationId, offer: offered)), !Task.isCancelled,
      !state.isAnyModalShowing
    else { return }
    state.showChatSetup = true
  }

  private func chatSetupKnown() {
    isChatSetupKnown = true
    deliverSharedInIfReady()
  }

  private func restoreReply() {
    guard let replyToId = storedDraft.replyToId else { return }
    launchWithErrorHandling { [self] in
      defer { replyRestoring = false }
      guard let original = try await getChatMessagesUseCase.message(replyToId),
        KotlinText.equals(original.conversationId, conversationId),
        state.canReply, state.replyingTo == nil, !state.isEditing
      else { return }
      state.replyingTo = quote(of: original)
      state.replyingToMessageId = original.id
    }
  }
}
