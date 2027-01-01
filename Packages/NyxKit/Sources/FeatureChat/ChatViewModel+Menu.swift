import AVFoundation
import Foundation
import NyxDesignSystem
import NyxDomain
import NyxFoundation
import NyxL10n
import NyxProtocol
import Observation

/// The header, the members sheet and the actions of the chat menu.
extension ChatViewModel {
  /// Navigate back to the previous screen.
  public func navigateBack() {
    eventSource.send(.navigateBack)
  }

  /// Observes the group's member list, and every member it has listed for naming senders.
  ///
  /// Started for every conversation: the member table is empty for one-to-one chats, so there is no
  /// need to wait for the conversation type to load before subscribing.
  func observeGroupMembers() {
    launchWithErrorHandling { [self] in
      do {
        for try await members in getGroupMembersUseCase(groupId: conversationId) {
          try Task.checkCancellation()
          state.groupMembers = members
        }
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        log.warning("Group member stream failed: \(errorTypeName(error))")
        state.groupMembers = []
      }
    }
    launchWithErrorHandling { [self] in
      do {
        for try await senders in getGroupSendersUseCase(groupId: conversationId) {
          try Task.checkCancellation()
          state.groupSenders = senders
        }
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        log.warning("Group sender stream failed: \(errorTypeName(error))")
        state.groupSenders = []
      }
    }
    launchWithErrorHandling { [self] in
      do {
        for try await picture in observeOwnPicture() {
          try Task.checkCancellation()
          state.ownPicture = picture
        }
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        log.warning("Own picture stream failed: \(errorTypeName(error))")
      }
    }
    // Who may remove a member, and why a closed group closed (`docs/protocols/groups.md`, "Leaving
    // and removal"). Both say no for a one-to-one chat, which has no member rows.
    launchWithErrorHandling { [self] in
      do {
        for try await admin in observeGroupAdminUseCase(groupId: conversationId) {
          try Task.checkCancellation()
          state.groupAdmin = admin
        }
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        log.warning("Group admin stream failed: \(errorTypeName(error))")
        state.groupAdmin = GroupAdmin()
      }
    }
    launchWithErrorHandling { [self] in
      var last: Bool?
      do {
        for try await groupIds in getGroupsWeWereRemovedFromUseCase() {
          try Task.checkCancellation()
          let removed = groupIds.contains { KotlinText.equals($0, conversationId) }
          if removed == last { continue }
          last = removed
          state.wasRemovedFromGroup = removed
        }
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        log.warning("Removed group stream failed: \(errorTypeName(error))")
        state.wasRemovedFromGroup = false
      }
    }
  }

  /// Follows why the attachment messages of this process failed for good
  /// (`docs/protocols/attachments.md`), so a failed bubble says it beside Retry. The map covers
  /// every chat; the rows pick their own messages out of it.
  func observeAttachmentSendFailures() {
    launchWithErrorHandling { [self] in
      let failures: AsyncStream<[String: AttachmentSendFailure]>
      do {
        failures = try observeAttachmentSendFailuresUseCase()
      } catch {
        log.warning("Attachment failure stream failed: \(errorTypeName(error))")
        state.attachmentSendFailures = [:]
        return
      }
      for await failure in failures {
        try Task.checkCancellation()
        state.attachmentSendFailures = failure
      }
    }
  }

  /// Tapping the header opens the member list: group chats only.
  public func onHeaderClicked() {
    guard state.isGroup else { return }
    state.showMembersSheet = true
  }

  public func onMembersSheetDismissed() {
    state.showMembersSheet = false
  }

  /// "Add members" from the member sheet: the same picker the group-creation flow uses.
  public func onAddMembersClicked() {
    state.showMembersSheet = false
    // Nobody can be invited into a group we left; the sheet does not offer it either
    if KotlinText.isBlank(conversationId) || state.isGroupLeft { return }
    eventSource.send(.openGroupMembers(groupId: conversationId))
  }

  /// "More options" raises the same sheet a long press on the chat list gives, so mute and delete
  /// are reachable from inside the conversation too. It stays closed until the conversation has
  /// loaded: the sheet renders that conversation's name and mute state.
  public func onMoreOptions() {
    guard state.conversation != nil else { return }
    state.showChatMenu = true
  }

  public func onChatMenuDismissed() {
    state.showChatMenu = false
  }

  /// The menu's "Use on this device": the word on what it costs opens in place of the menu, every
  /// time.
  public func onChatSetupRequested() {
    state.showChatMenu = false
    state.showChatSetup = state.canAskForChat
  }

  /// The word is closed, by either answer or without one. Where it offered the setup, it does not
  /// come up by itself again for this chat; one that could only explain is not that word.
  public func onChatSetupClosed() {
    state.showChatSetup = false
    guard state.chatSetupOffered, let chatAsks else { return }
    let id = conversationId
    Task { await chatAsks.explained(id) }
  }

  /// Yes. An ask that cannot be made now says so; one that is made goes on when the screen is left.
  public func onChatSetupAccepted() {
    onChatSetupClosed()
    guard let chatAsks else { return }
    let id = conversationId
    launchWithErrorHandling { [self] in
      if !(await chatAsks.ask(id)) { messageSource.send(.errorNeedsConnection) }
    }
  }

  /// The menu's "Disappearing messages": the choice opens in place of the menu.
  public func onTimerSheetRequested() {
    state.showChatMenu = false
    state.showTimerSheet = state.canSetTimer
  }

  public func onTimerSheetDismissed() {
    state.showTimerSheet = false
  }

  /// A choice in the timer sheet: `secs` seconds, 0 for off. The change is stored with its line in
  /// the chat and goes to the other side from the control outbox, which keeps it until it is
  /// confirmed.
  public func onTimerOptionChosen(_ secs: Int) {
    state.showTimerSheet = false
    if KotlinText.isBlank(conversationId) { return }
    launchWithErrorHandling { [self] in
      _ = try await setChatTimerUseCase(
        SetChatTimerParams(conversationId: conversationId, secs: secs))
    }
  }

  /// The composer's "View once" switch.
  public func onViewOnceChanged(_ viewOnce: Bool) {
    state.viewOnce = viewOnce && state.viewOnceOffered
  }

  public func onMuteSheetDismissed() {
    state.showMuteSheet = false
  }

  /// A choice in the mute sheet.
  public func onMuteDurationChosen(_ duration: MuteDuration) {
    state.showMuteSheet = false
    setMuted(duration)
  }

  /// The menu's "Media, links and files": the menu closes and the conversation's media screen
  /// opens.
  public func onMediaClicked() {
    if KotlinText.isBlank(conversationId) { return }
    state.showChatMenu = false
    eventSource.send(.openConversationMedia(conversationId: conversationId))
  }

  /// CHAT does nothing here: the sheet is shown from inside the very chat it would open.
  public func onChatMenuActionClicked(_ action: ChatMenuAction) {
    switch action {
    case .mute:
      state.showChatMenu = false
      state.showMuteSheet = true
      return
    case .unmute: setMuted(nil)
    case .delete:
      state.showChatMenu = false
      state.showDeleteConfirmation = true
      return
    case .search: onSearchStarted()
    case .chat:
      break
    }
    onChatMenuDismissed()
  }

  /// "Block" from the overflow menu: the menu closes and the question replaces it.
  public func onBlockClicked() {
    guard state.canBlock else { return }
    state.showChatMenu = false
    state.showBlockConfirmation = true
  }

  public func onBlockDismissed() {
    state.showBlockConfirmation = false
  }

  public func onBlockConfirmed() {
    state.showBlockConfirmation = false
    setBlocked(true)
  }

  /// "Report" from the overflow menu: the menu closes and the report sheet replaces it.
  public func onReportClicked() {
    guard state.canReport else { return }
    state.showChatMenu = false
    state.showReportSheet = true
  }

  public func onReportDismissed() {
    state.showReportSheet = false
  }

  /// The report's "also block", once the mail app has opened or none could.
  public func onReportBlock() {
    setBlocked(true)
  }

  /// "Unblock", from the menu or the bar that replaces the composer. It applies at once.
  public func onUnblockClicked() {
    state.showChatMenu = false
    setBlocked(false)
  }

  /// "Close whistle" from the overflow menu.
  ///
  /// The menu closes first and the confirmation replaces it, so the two sheets never stack.
  public func onCloseWhistleClicked() {
    guard state.canCloseWhistle else { return }
    state.showChatMenu = false
    state.showCloseWhistleConfirmation = true
  }

  public func onCloseWhistleDismissed() {
    state.showCloseWhistleConfirmation = false
  }

  /// Sends `whistle-close` and marks the conversation CLOSED.
  ///
  /// The user stays in the conversation rather than being navigated out: the history is the point
  /// of closing rather than deleting, and the CLOSED banner is what tells them it worked. The toast
  /// is the acknowledgement; the banner is the state.
  ///
  /// A failure is announced too. Silently leaving the whistle open would let a source believe they
  /// had ended contact when they had not, the one misunderstanding this feature cannot afford.
  public func onCloseWhistleConfirmed() {
    state.showCloseWhistleConfirmation = false

    guard !KotlinText.isBlank(conversationId), state.isWhistle else { return }

    state.isClosingWhistle = true
    launchWithErrorHandling { [self] in
      switch await closeWhistleUseCase(conversationId: conversationId) {
      case .success:
        state.isClosingWhistle = false
        messageSource.send(.whistlesClosedToast)
      case .error:
        log.warning("Failed to close the whistle")
        state.isClosingWhistle = false
        messageSource.send(.whistlesErrorCloseFailed)
      case .loading:
        state.isClosingWhistle = true
      }
    }
  }

  /// "Leave group" from the overflow menu.
  ///
  /// The menu closes first and the confirmation replaces it, so the two sheets never stack.
  public func onLeaveGroupClicked() {
    guard state.canLeaveGroup else { return }
    state.showChatMenu = false
    state.showLeaveGroupConfirmation = true
  }

  public func onLeaveGroupDismissed() {
    state.showLeaveGroupConfirmation = false
    state.chosenSuccessorDid = nil
  }

  /// The admin's leave sheet or delete dialog: `memberGroupDid` takes over.
  public func onSuccessorChosen(_ memberGroupDid: String) {
    state.chosenSuccessorDid = memberGroupDid
  }

  /// "New group with the same members", from the member sheet of a group that has no admin: closes
  /// the sheet and answers the name the new group starts with, or nil where it is not offered.
  /// Nothing goes to the old group.
  public func onNewGroupWithSameMembers() -> String? {
    state.showMembersSheet = false
    guard !KotlinText.isBlank(conversationId), state.groupAdmin.isGone else { return nil }
    return state.conversation?.name ?? ""
  }

  /// Leaves the group: the conversation becomes CLOSED and the other members are told.
  ///
  /// The user stays in the conversation, as after closing a whistle: the history is why leaving is
  /// not deleting, and the banner that replaces the composer is what tells them it worked. The
  /// toast is the acknowledgement. A failure is announced too, so nobody believes they left a group
  /// that still delivers to them.
  public func onLeaveGroupConfirmed() {
    // Read before the sheet closes: what it showed as picked is what leaves
    let asAdmin = state.leaveAsAdmin
    state.showLeaveGroupConfirmation = false
    state.chosenSuccessorDid = nil
    if asAdmin == .onMainDevice { return }

    guard !KotlinText.isBlank(conversationId), state.canLeaveGroup else { return }

    state.isLeavingGroup = true
    launchWithErrorHandling { [self] in
      let result = await leaveGroupUseCase(
        groupId: conversationId, successor: asAdmin?.choice?.chosen)
      state.isLeavingGroup = false
      if case .success = result {
        messageSource.send(.groupLeftToast)
      } else {
        log.warning("Failed to leave the group")
        messageSource.send(.groupLeaveFailed)
      }
    }
  }

  /// The remove action of a member in the member sheet (`docs/protocols/groups.md`, "Leaving and
  /// removal"): the sheet closes and the confirmation, naming the member, replaces it, so the two
  /// never stack. Only a member the screen offers to remove gets that far.
  public func onRemoveMemberClicked(_ memberGroupDid: String) {
    guard
      let member = state.members.first(where: {
        KotlinText.equals($0.groupDid, memberGroupDid) && $0.canRemove
      })
    else { return }
    state.showMembersSheet = false
    state.memberPendingRemoval = member
  }

  /// The creator's new name for the group, from the member sheet: stored and sent, and shown at
  /// once through the conversation.
  public func onRenameGroup(_ name: String) {
    guard !KotlinText.isBlank(conversationId), state.canRenameGroup else { return }

    launchWithErrorHandling { [self] in
      _ = try await renameGroupUseCase(groupId: conversationId, name: name)
    }
  }

  /// The creator's photo for the group, from the member sheet: made into a picture, stored and
  /// sent, and shown at once through the conversation.
  public func onGroupPictureChosen(_ photo: Data) {
    guard !KotlinText.isBlank(conversationId), state.canRenameGroup else { return }

    launchWithErrorHandling { [self] in
      guard let jpeg = await makeAvatar(photo) else {
        messageSource.send(.settingsProfilePictureFailed)
        return
      }
      _ = try await setGroupPictureUseCase?(groupId: conversationId, jpeg: jpeg)
    }
  }

  public func onGroupPictureRemoved() {
    guard !KotlinText.isBlank(conversationId), state.canRenameGroup else { return }

    launchWithErrorHandling { [self] in
      _ = try await setGroupPictureUseCase?(groupId: conversationId, jpeg: nil)
    }
  }

  public func onRemoveMemberDismissed() {
    state.memberPendingRemoval = nil
  }

  /// Removes the member the confirmation named: their row becomes a removed member's, and every
  /// member, them included, is told. The toast is the acknowledgement; a failure is announced too,
  /// so nobody believes a member is gone who still receives the group.
  public func onRemoveMemberConfirmed() {
    let member = state.memberPendingRemoval
    state.memberPendingRemoval = nil

    guard let member, !KotlinText.isBlank(conversationId), state.canRemoveMembers else { return }

    state.isRemovingMember = true
    launchWithErrorHandling { [self] in
      let result = await removeGroupMemberUseCase(
        groupId: conversationId, memberGroupDid: member.groupDid)
      state.isRemovingMember = false
      if case .success = result {
        messageSource.send(.groupRemovedToast)
      } else {
        log.warning("Failed to remove a group member")
        messageSource.send(.groupRemoveFailed)
      }
    }
  }

  /// The use case's error names the failure's type, which is all the log says of it.
  private func setMuted(_ duration: MuteDuration?) {
    guard !KotlinText.isBlank(conversationId) else { return }

    launchWithErrorHandling { [self] in
      switch try await setConversationMutedUseCase(
        conversationId: conversationId, duration: duration)
      {
      case .success:
        log.debug("Conversation mute state updated")
      case .error(let errorType):
        log.warning("Failed to update mute state: \(errorType)")
        messageSource.send(.errorConversationUpdateFailed)
      }
    }
  }

  private func setBlocked(_ blocked: Bool) {
    guard blocked ? state.canBlock : state.isBlocked else { return }
    launchWithErrorHandling { [self] in
      let result = try await setConversationBlockedUseCase(
        conversationId: conversationId, blocked: blocked)
      if case .error(let errorType) = result {
        log.warning("Failed to update block state: \(errorType)")
        messageSource.send(.errorConversationUpdateFailed)
      }
    }
  }

  public func onDeleteConfirmationDismissed() {
    state.showDeleteConfirmation = false
    state.chosenSuccessorDid = nil
  }

  /// Deleting the conversation we are looking at leaves nothing to show, so a successful delete
  /// leaves the screen. A failure keeps the user here rather than dropping them out of a chat that
  /// still exists.
  ///
  /// A whistle whose organisation cannot be reached for `alsoOnOtherSide` deletes nothing and offers
  /// a retry, or a delete on this phone only.
  public func onDeleteConfirmed(alsoOnOtherSide: Bool = false) {
    // Who takes over a group we are the admin of, as the dialog showed it
    let successor = state.leaveAsAdmin?.choice?.chosen
    state.chosenSuccessorDid = nil
    state.showChatMenu = false
    state.showDeleteConfirmation = false
    state.showDeleteUnreachable = false

    guard !KotlinText.isBlank(conversationId) else { return }

    launchWithErrorHandling { [self] in
      deleting = true
      state.showDeleteProgress =
        alsoOnOtherSide && state.conversation.map { $0.type == .whistle } == true
      defer { state.showDeleteProgress = false }
      // The use case runs the delete in a task of its own, which leaving the screen does not
      // cancel between the frame to the organisation and the local erase
      let params = DeleteConversationUseCase.Params(
        conversationId: conversationId, forEveryone: alsoOnOtherSide, successor: successor)
      switch try await deleteConversationUseCase(params) {
      case .success:
        if alsoOnOtherSide, let name = state.conversation?.displayName { onDeleteAsked(name) }
        eventSource.send(.navigateBack)
      case .unreachable:
        deleting = false
        state.showDeleteUnreachable = true
      case .adminOnMainDevice:
        deleting = false
        messageSource.send(.groupLeaveOnMain)
      case .error(let errorType):
        deleting = false
        log.warning("Failed to delete conversation: \(errorType)")
        messageSource.send(.errorConversationDeleteFailed)
      }
    }
  }

  public func onDeleteUnreachableDismissed() {
    state.showDeleteUnreachable = false
  }

  /// The conversation vanished while the chat was on screen, because the other side deleted it: the
  /// screen has nothing to show, so it closes with a short line. Our own delete closes it itself.
  ///
  /// A screen pushed over the chat (the media, the attachment viewer, the members) cancels the
  /// chat's event streams, which would drop both lines: the chat keeps the news until it is on
  /// screen again, and `takeGoneWhileCovered` hands it over.
  func onConversationGone(_ gone: Conversation) {
    guard !deleting else { return }
    // A PENDING direct chat the accept of the same peer folded into its live twin is not a
    // deletion: the person is taken to the twin without a word
    if gone.type == .direct, gone.status == .pending,
      let peer = gone.participants.first(where: { !$0.isCurrentUser })?.userId
    {
      Task { [weak self] in
        guard let self else { return }
        let twin = await findChatWith(peer)
        if let twin, twin.id != gone.id { replaceWith(twin.id) } else { announceGone() }
      }
      return
    }
    announceGone()
  }

  private func replaceWith(_ conversationId: String) {
    guard screenShown else {
      takenOverWhileCovered = conversationId
      return
    }
    eventSource.send(.openTakenOverChat(conversationId: conversationId))
  }

  private func announceGone() {
    guard screenShown else {
      goneWhileCovered = true
      return
    }
    messageSource.send(.chatNoLongerAvailable)
    eventSource.send(.navigateBack)
  }

  /// Whether the conversation was deleted by the other side while another screen covered the
  /// chat. The screen that finds it on its return closes with the same line as one that was in
  /// view.
  public func takeGoneWhileCovered() -> Bool {
    defer { goneWhileCovered = false }
    return goneWhileCovered
  }

  /// The chat that took over this one while another screen covered it, if one did.
  public func takeTakenOverWhileCovered() -> String? {
    defer { takenOverWhileCovered = nil }
    return takenOverWhileCovered
  }
}
