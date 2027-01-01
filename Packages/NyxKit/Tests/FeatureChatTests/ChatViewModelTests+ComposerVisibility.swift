import Foundation
import NyxDesignSystem
import NyxDomain
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing

@testable import FeatureChat

/// The tests of `ChatViewModelTests` on composer visibility; leaving a group; removing a member
/// (docs/protocols/groups.md, "Leaving and removal"); whistle composer; update required; tor for
/// all chats; header overflow menu.
extension ChatViewModelTests {
  // MARK: Composer visibility
  //
  // The chat data observation's first value clears both loading flags before any row arrives, so
  // the composer keys off the conversation row itself.

  @Test("the composer is off until the conversation has loaded")
  func composerOffUntilLoaded() async {
    let vm = fixture.makeViewModel()
    vm.onAppear()

    // Then nothing has loaded yet
    #expect(!vm.state.showsComposer)

    #expect(await advanceUntilIdle(vm))
    #expect(vm.state.showsComposer)
  }

  @Test("the composer waits for a conversation row that has not arrived")
  func composerWaitsForRow() async {
    // Given a conversation stream that has not given its row yet
    let (conversations, continuation) = AsyncThrowingStream.makeStream(
      of: Conversation?.self, throwing: (any Error).self)
    fixture.getConversationById.stub(conversations)
    let vm = fixture.makeViewModel()
    vm.onAppear()
    #expect(await waitUntil { !vm.state.isLoadingConversation })

    // Then the loading flags are already clear, and still there is no composer
    #expect(vm.state.conversation == nil)
    #expect(!vm.state.isLoadingConversation)
    #expect(!vm.state.showsComposer)

    // When
    continuation.yield(ChatFixture.testConversation())

    // Then
    #expect(await waitUntil { vm.state.showsComposer })
    continuation.finish()
  }

  @Test("a conversation that is not found has no composer")
  func notFoundNoComposer() async {
    fixture.stubConversation(nil)

    let state = await fixture.loadedViewModel().state

    #expect(state.conversation == nil)
    #expect(!state.showsComposer)
  }

  @Test("a closed whistle never shows its composer on the way in")
  func closedWhistleNoComposer() async {
    // Given
    var whistle = ChatFixture.testConversation()
    whistle.name = "Nyx Demo Desk"
    whistle.type = .whistle
    whistle.status = .closed
    whistle.orgId = "org_demo"
    fixture.stubConversation(whistle)
    let vm = fixture.makeViewModel()
    let seen = ObservedValues { vm.state.showsComposer }

    // When
    vm.onAppear()
    #expect(await advanceUntilIdle(vm))

    // Then not even for the frames before the row arrives
    #expect(vm.state.isWhistleClosed)
    #expect(Array(Set(seen.values)) == [false])
  }

  @Test("a loaded one-to-one conversation shows its composer")
  func directShowsComposer() async {
    let state = await fixture.loadedViewModel().state

    #expect(state.showsComposer)
    #expect(state.canSendMessage)
  }

  @Test("a loaded group shows its composer")
  func groupShowsComposer() async {
    let state = await fixture.groupViewModel().state

    #expect(state.isGroup)
    #expect(state.showsComposer)
    #expect(state.canSendMessage)
  }

  // MARK: Leaving a group

  @Test("Leave group from the menu swaps the menu for the confirmation")
  func leaveSwapsMenu() async {
    let vm = await fixture.groupViewModel()

    vm.onMoreOptions()
    vm.onLeaveGroupClicked()

    #expect(!vm.state.showChatMenu)
    #expect(vm.state.showLeaveGroupConfirmation)
    #expect(!leaveCalled())
  }

  @Test("cancelling the confirmation leaves the group as it was")
  func cancelLeave() async {
    let vm = await fixture.groupViewModel()

    vm.onLeaveGroupClicked()
    vm.onLeaveGroupDismissed()
    #expect(await advanceUntilIdle(vm))

    #expect(!vm.state.showLeaveGroupConfirmation)
    #expect(!leaveCalled())
  }

  @Test("confirming leaves the group and says so")
  func confirmLeave() async {
    // Given
    fixture.groupRepository.stub {
      $0.leaveGroup = { _ in .success(GroupFanOutResult(sent: 1, queued: 0)) }
    }
    let vm = await fixture.groupViewModel()
    let toasts = StreamLog(vm.transientMessages)

    // When
    vm.onLeaveGroupClicked()
    vm.onLeaveGroupConfirmed()
    #expect(await advanceUntilIdle(vm))

    // Then
    #expect(await toasts.waitFor(count: 1))
    #expect(fixture.groupRepository.calls.contains(.leaveGroup(groupId: conversationId)))
    #expect(!vm.state.showLeaveGroupConfirmation)
    #expect(!vm.state.isLeavingGroup)
    #expect(toasts.elements == [.groupLeftToast])
  }

  @Test("a leave that fails says so")
  func leaveFails() async {
    // Given
    fixture.groupRepository.stub {
      $0.leaveGroup = { _ in .error(.databaseError(message: "database locked")) }
    }
    let vm = await fixture.groupViewModel()
    let toasts = StreamLog(vm.transientMessages)

    // When
    vm.onLeaveGroupClicked()
    vm.onLeaveGroupConfirmed()
    #expect(await advanceUntilIdle(vm))

    // Then
    #expect(await toasts.waitFor(count: 1))
    #expect(!vm.state.isLeavingGroup)
    #expect(toasts.elements == [.groupLeaveFailed])
  }

  @Test("the admin's leave names the member picked, the longest standing one until then")
  func leaveAsAdmin() async {
    fixture.stubGroupAdmin(
      GroupAdmin(isUs: true, successors: [ChatFixture.peerGroupDid], unable: ["did:key:zOld"]))
    fixture.groupRepository.stub {
      $0.leaveGroup = { _ in .success(GroupFanOutResult(sent: 1, queued: 0)) }
    }
    let vm = await fixture.groupViewModel()

    vm.onLeaveGroupClicked()
    #expect(vm.state.leaveAsAdmin?.choice?.chosen == ChatFixture.peerGroupDid)
    #expect(vm.state.leaveAsAdmin?.choice?.someNotListed == true)
    vm.onLeaveGroupConfirmed()
    #expect(await advanceUntilIdle(vm))

    #expect(
      fixture.groupRepository.calls.contains(
        .handGroupTo(groupId: conversationId, successor: ChatFixture.peerGroupDid)))
  }

  @Test(
    "the admin on a linked device leaves nothing, and a group without an admin offers a new one")
  func linkedAdminAndNoAdmin() async {
    fixture.stubGroupAdmin(
      GroupAdmin(isUs: true, successors: [ChatFixture.peerGroupDid], onMainDevice: false))
    let linked = await fixture.groupViewModel()
    linked.onLeaveGroupClicked()
    linked.onLeaveGroupConfirmed()
    #expect(await advanceUntilIdle(linked))
    #expect(!linked.state.showLeaveGroupConfirmation)
    #expect(!leaveCalled())
    #expect(linked.onNewGroupWithSameMembers() == nil)

    fixture.stubGroupAdmin(GroupAdmin(isGone: true))
    let orphaned = await fixture.groupViewModel()
    orphaned.onHeaderClicked()
    #expect(orphaned.onNewGroupWithSameMembers() == ChatFixture.groupConversation().name)
    #expect(!orphaned.state.showMembersSheet)
  }

  @Test("leaving is not offered outside an active group")
  func leaveNotOffered() async {
    // Given a direct chat, and a group we left
    let direct = await fixture.loadedViewModel()
    var leftGroup = ChatFixture.groupConversation()
    leftGroup.id = "group-left"
    leftGroup.status = .closed
    fixture.stubConversation(leftGroup)
    let left = await fixture.loadedViewModel(id: "group-left")

    // When
    direct.onLeaveGroupClicked()
    direct.onLeaveGroupConfirmed()
    left.onLeaveGroupClicked()
    left.onLeaveGroupConfirmed()
    #expect(await advanceUntilIdle(direct))
    #expect(await advanceUntilIdle(left))

    // Then neither asks, and nothing is left
    #expect(!direct.state.showLeaveGroupConfirmation)
    #expect(!left.state.showLeaveGroupConfirmation)
    #expect(!leaveCalled())
  }

  @Test("a group we left keeps no composer and offers no invite")
  func leftGroupNoComposer() async {
    // Given
    var leftGroup = ChatFixture.groupConversation()
    leftGroup.status = .closed
    fixture.stubConversation(leftGroup)
    var vm: ChatViewModel? = await fixture.loadedViewModel()
    let events = StreamLog(vm!.events)

    // When
    vm!.onAddMembersClicked()
    #expect(await advanceUntilIdle(vm!))
    let state = vm!.state
    vm = nil

    // Then
    #expect(state.isGroupLeft)
    #expect(!state.showsComposer)
    #expect(!state.canSendMessage)
    #expect(!state.canRetrySend)
    #expect(await events.waitForEnd())
    #expect(events.elements.isEmpty)
  }

  @Test("a group we left retries no failed message, from the bubble or from a tile")
  func leftGroupNoRetry() async {
    // Given
    var leftGroup = ChatFixture.groupConversation()
    leftGroup.status = .closed
    fixture.stubConversation(leftGroup)
    let vm = await fixture.loadedViewModel()

    // When
    vm.onRetryMessage("failed_message_1")
    vm.onAttachmentAction(ChatFixture.attachmentUi(.failed, isOwn: true), .retry)
    #expect(await advanceUntilIdle(vm))

    // Then nothing is re-sent
    #expect(!resendCalled())
  }

  // MARK: Removing a member (docs/protocols/groups.md, "Leaving and removal")

  @Test("the creator is offered the removal of every other member, and never of themselves")
  func creatorOfferedRemoval() async {
    fixture.stubIsGroupCreator(true)

    let state = await fixture.groupViewModelWithMembers().state

    #expect(state.canRemoveMembers)
    #expect(state.members.map(\.canRemove) == [false, true])
  }

  @Test("a member who did not create the group is offered no removal, and the action does nothing")
  func nonCreatorNoRemoval() async {
    fixture.stubIsGroupCreator(false)
    let vm = await fixture.groupViewModelWithMembers()

    vm.onRemoveMemberClicked(ChatFixture.peerGroupDid)
    vm.onRemoveMemberConfirmed()
    #expect(await advanceUntilIdle(vm))

    #expect(!vm.state.canRemoveMembers)
    #expect(vm.state.members.allSatisfy { !$0.canRemove })
    #expect(vm.state.memberPendingRemoval == nil)
    #expect(!removeCalled())
  }

  @Test("the remove action closes the member sheet and asks first, naming the member")
  func removeAsksFirst() async {
    // Given the creator has the member sheet open
    fixture.stubIsGroupCreator(true)
    let vm = await fixture.groupViewModelWithMembers()
    vm.onHeaderClicked()

    // When
    vm.onRemoveMemberClicked(ChatFixture.peerGroupDid)

    // Then
    #expect(!vm.state.showMembersSheet)
    #expect(vm.state.memberPendingRemoval?.groupDid == ChatFixture.peerGroupDid)
    #expect(vm.state.memberPendingRemoval?.name == "Mark Anderson")
    #expect(!removeCalled())
  }

  @Test("the remove action is not offered on our own row")
  func noRemoveOwnRow() async {
    fixture.stubIsGroupCreator(true)
    let vm = await fixture.groupViewModelWithMembers()

    vm.onRemoveMemberClicked(ChatFixture.ownGroupDid)

    #expect(vm.state.memberPendingRemoval == nil)
  }

  @Test("cancelling the removal keeps the member")
  func cancelRemoval() async {
    fixture.stubIsGroupCreator(true)
    let vm = await fixture.groupViewModelWithMembers()

    vm.onRemoveMemberClicked(ChatFixture.peerGroupDid)
    vm.onRemoveMemberDismissed()
    #expect(await advanceUntilIdle(vm))

    #expect(vm.state.memberPendingRemoval == nil)
    #expect(!removeCalled())
  }

  @Test("confirming removes the member and says so")
  func confirmRemoval() async {
    // Given
    fixture.stubIsGroupCreator(true)
    fixture.groupRepository.stub {
      $0.removeMember = { _, _ in .success(GroupFanOutResult(sent: 1, queued: 0)) }
    }
    let vm = await fixture.groupViewModelWithMembers()
    let toasts = StreamLog(vm.transientMessages)

    // When
    vm.onRemoveMemberClicked(ChatFixture.peerGroupDid)
    vm.onRemoveMemberConfirmed()
    #expect(await advanceUntilIdle(vm))

    // Then
    #expect(await toasts.waitFor(count: 1))
    #expect(
      fixture.groupRepository.calls.contains(
        .removeMember(groupId: conversationId, memberGroupDid: ChatFixture.peerGroupDid)))
    #expect(vm.state.memberPendingRemoval == nil)
    #expect(!vm.state.isRemovingMember)
    #expect(toasts.elements == [.groupRemovedToast])
  }

  @Test("a removal that fails says so")
  func removalFails() async {
    // Given
    fixture.stubIsGroupCreator(true)
    fixture.groupRepository.stub {
      $0.removeMember = { _, _ in .error(.databaseError(message: "database locked")) }
    }
    let vm = await fixture.groupViewModelWithMembers()
    let toasts = StreamLog(vm.transientMessages)

    // When
    vm.onRemoveMemberClicked(ChatFixture.peerGroupDid)
    vm.onRemoveMemberConfirmed()
    #expect(await advanceUntilIdle(vm))

    // Then
    #expect(await toasts.waitFor(count: 1))
    #expect(toasts.elements == [.groupRemoveFailed])
    #expect(!vm.state.isRemovingMember)
  }

  @Test("a group its creator closed by removing us reads as removed, one we left as left")
  func removedVersusLeft() async {
    // Given a CLOSED group, and the groups whose creator removed us as the repository says them
    var closed = ChatFixture.groupConversation()
    closed.status = .closed
    fixture.stubConversation(closed)
    let (removedGroups, continuation) = AsyncThrowingStream.makeStream(
      of: Set<String>.self, throwing: (any Error).self)
    fixture.groupRepository.stub { $0.getGroupsWeWereRemovedFrom = { removedGroups } }
    continuation.yield([])
    let vm = fixture.makeViewModel()
    vm.onAppear()
    #expect(await waitUntil { vm.state.isGroupLeft })

    // Then while nothing says we were removed, it reads as left
    #expect(!vm.state.isGroupRemoved)

    // When the repository says its creator removed us
    continuation.yield([conversationId])

    // Then it reads as removed
    #expect(await waitUntil { vm.state.isGroupRemoved })
    #expect(vm.state.isGroupLeft)
    #expect(!vm.state.canRemoveMembers)
    continuation.finish()
  }

  // MARK: Whistle composer

  @Test("a loaded open whistle shows its composer")
  func openWhistleComposer() async {
    let state = await fixture.whistleViewModel().state

    #expect(state.isWhistle)
    #expect(state.showsComposer)
    #expect(state.canSendMessage)
  }

  @Test("a loaded pending whistle shows its composer but it takes no input")
  func pendingWhistleComposer() async {
    // Given acceptance opens it, so it stays in place, disabled
    let state = await fixture.whistleViewModel(status: .pending).state

    #expect(state.isWhistlePending)
    #expect(state.showsComposer)
    #expect(!state.canSendMessage)
  }

  // MARK: Update required

  @Test("a chat opened while an update is asked for shows its composer off, with no banner")
  func updateRequiredHoldsTheComposer() async {
    // Given the mediator asks for a newer build
    fixture.updateRequiredValues = [UpdateRequired(minClient: 50)]

    let state = await fixture.loadedViewModel().state

    // Then the composer stays on screen but takes nothing, and no banner is drawn
    #expect(state.showsComposer)
    #expect(state.isSendingHeld)
    #expect(!state.canSendMessage)
    #expect(!state.canReply)
    #expect(ChatStatusBannerContent(state: state) == nil)
  }

  @Test("the composer opens again once the mediator stops asking for an update")
  func updateRequiredLifted() async {
    // Given an ask that is withdrawn
    fixture.updateRequiredValues = [UpdateRequired(minClient: 50), nil]

    let state = await fixture.loadedViewModel().state

    // Then
    #expect(!state.isSendingHeld)
    #expect(state.canSendMessage)
    #expect(ChatStatusBannerContent(state: state) == nil)
  }

  @Test("a chat sends nothing while an update is asked for, whatever reaches the send")
  func updateRequiredSendsNothing() async {
    // Given a draft in a chat opened while an update is asked for
    fixture.updateRequiredValues = [UpdateRequired(minClient: nil)]
    let vm = await fixture.loadedViewModel()
    vm.updateMessageInput("hello")

    // When
    vm.sendMessage()
    #expect(await advanceUntilIdle(vm))

    // Then the draft is kept and no message is sent
    #expect(vm.state.messageInput == "hello")
    #expect(fixture.sendMessage.calls.isEmpty)
  }

  // MARK: Header overflow menu

  @Test("onMoreOptions opens the chat menu once the conversation has loaded")
  func moreOptionsOpens() async {
    let vm = await fixture.loadedViewModel()

    vm.onMoreOptions()

    #expect(vm.state.showChatMenu)
  }

  @Test("onMoreOptions stays closed while the conversation is still null")
  func moreOptionsClosedWithoutConversation() async {
    // Given a chat whose conversation never resolves
    fixture.stubConversation(nil)
    let vm = await fixture.loadedViewModel()

    // When the sheet would have nothing to render
    vm.onMoreOptions()

    #expect(!vm.state.showChatMenu)
  }

  @Test("MUTE from the header menu mutes this conversation")
  func muteFromMenu() async {
    let vm = await fixture.loadedViewModel()

    vm.onMoreOptions()
    vm.onChatMenuActionClicked(.mute)
    // The menu gives way to the sheet that asks for how long
    #expect(!vm.state.showChatMenu && vm.state.showMuteSheet)
    vm.onMuteDurationChosen(.always)
    #expect(await advanceUntilIdle(vm))

    #expect(
      fixture.messageRepository.calls.contains(
        .setConversationMuted(conversationId: conversationId, mutedUntil: .max)))
    #expect(!vm.state.showMuteSheet)
  }

  @Test("DELETE from the header menu asks for confirmation first")
  func deleteAsksFirst() async {
    let vm = await fixture.loadedViewModel()

    vm.onMoreOptions()
    vm.onChatMenuActionClicked(.delete)
    #expect(await advanceUntilIdle(vm))

    #expect(!deleteCalled())
    // The menu gives way to the confirmation
    #expect(!vm.state.showChatMenu)
    #expect(vm.state.showDeleteConfirmation)
  }

  @Test("confirmed delete removes the conversation and leaves the screen")
  func confirmedDelete() async {
    let vm = await fixture.loadedViewModel()
    let events = StreamLog(vm.events)

    vm.onDeleteConfirmed()
    #expect(await advanceUntilIdle(vm))

    // Then nothing is left to show here
    #expect(await events.waitFor(count: 1))
    #expect(deleteCalled())
    #expect(events.elements == [.navigateBack])
    #expect(!vm.state.showDeleteConfirmation)
  }

  @Test("failed delete keeps the user in the chat")
  func failedDelete() async {
    // Given
    fixture.messageRepository.stub {
      $0.deleteConversation = { _ in throw TestFailure("database is locked") }
    }
    var vm: ChatViewModel? = await fixture.loadedViewModel()
    let events = StreamLog(vm!.events)

    // When
    vm!.onDeleteConfirmed()
    #expect(await advanceUntilIdle(vm!))
    vm = nil

    // Then the conversation still exists, so navigating away would strand the user
    #expect(await events.waitForEnd())
    #expect(events.elements.isEmpty)
  }
}
