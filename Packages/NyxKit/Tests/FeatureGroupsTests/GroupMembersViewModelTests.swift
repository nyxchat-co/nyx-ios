import NyxFoundation
import NyxTestSupport
import Testing
import os

@testable import FeatureGroups
@testable import NyxDomain

/// The group member picker: nyx-android's `GroupMembersViewModelTest`, case for case, with the same
/// names. Who shows up as a candidate, how selection and search behave, and what happens when part
/// of the invite fan-out fails.
///
/// Android's `NavigationHandler` mock becomes the view model's events: a navigation it verifies is
/// an event in the log, and one it verifies `never()` is a log that ended empty when the view model
/// went. Android's `SavedStateHandle` holding a selection is a `GroupMembersSavedState`.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct GroupMembersViewModelTests {
  private nonisolated static let groupId = "group-1"
  private nonisolated static let aliceDid = "did:peer:alice"
  private nonisolated static let bobDid = "did:peer:bob"
  private let told = OSAllocatedUnfairLock(initialState: [[String]]())

  /// Most tests start from a group nobody has been invited to yet, created on this device: the
  /// fake's standing marks nobody unless a test says otherwise.
  private let groupRepository = FakeGroupRepository()
  private let socket = FakeWebSocketRepository(connected: true)
  private let getConversations = StubNoParamsUseCase<
    AsyncThrowingStream<[Conversation], any Error>
  >(answer: { TestStreams.of([]) })

  @Test("should list only active direct conversations as candidates")
  func onlyActiveDirect() async {
    // Given
    stubConversations([
      Self.directConversation("c1", Self.aliceDid, "Alice"),
      Self.directConversation("c2", Self.bobDid, "Bob"),
      Self.directConversation("c3", "did:peer:pending", "Pending", status: .pending),
      Self.groupConversation("c4", "Some group"),
    ])

    // When
    let state = await loadedViewModel().state

    // Then
    #expect(state.candidates.map(\.pairwiseDid) == [Self.aliceDid, Self.bobDid])
    #expect(!state.isLoading)
    #expect(!state.showEmptyState)
  }

  @Test("a contact is listed by nickname and picture, and invited under the name they chose")
  func nicknameStaysHere() async {
    var chat = Self.directConversation("c1", Self.aliceDid, "Alice")
    chat.nickname = "Mum"
    chat.hasAvatar = true
    chat.avatarRev = 3
    stubConversations([chat])
    groupRepository.stub {
      $0.sendGroupInvite = { _, _, _ in .success(Self.groupInvite(Self.aliceDid)) }
    }
    let vm = await loadedViewModel()
    #expect(vm.state.candidates.map(\.displayName) == ["Mum"])
    #expect(vm.state.candidates.map(\.picture) == [.avatar(of: "c1", rev: 3)])

    vm.onCandidateToggled(Self.aliceDid)
    vm.onInviteClicked()
    #expect(await advanceUntilIdle(vm))
    #expect(
      invites() == [
        .sendGroupInvite(
          groupId: Self.groupId, contactPairwiseDid: Self.aliceDid, contactName: "Alice")
      ])
  }

  @Test("a new group with another's members starts with our contacts among them, picked once")
  func startsWithTheSameMembers() async {
    stubConversations([
      Self.directConversation("c1", Self.aliceDid, "Alice"),
      Self.directConversation("c2", Self.bobDid, "Bob"),
    ])
    let members = [
      GroupMember(name: "Alice", groupDid: "did:peer:g-alice", chatId: "c1"),
      GroupMember(name: "Carol", groupDid: "did:peer:g-carol"),
    ]
    groupRepository.stub { $0.getGroupMembers = { _ in TestStreams.of(members) } }
    let saved = GroupMembersSavedState()

    let first = makeViewModel(savedState: saved, sameMembersAs: "group-0")
    first.onAppear()
    #expect(await advanceUntilIdle(first))
    #expect(first.state.contactsOnly)
    #expect(first.state.selectedDids == [Self.aliceDid])

    first.onCandidateToggled(Self.aliceDid)
    let again = makeViewModel(savedState: saved, sameMembersAs: "group-0")
    again.onAppear()
    #expect(await advanceUntilIdle(again))
    #expect(again.state.selectedDids.isEmpty)
  }

  @Test("should show the empty state when there are no direct conversations")
  func emptyState() async {
    // Given
    stubConversations([])

    // When
    let state = await loadedViewModel().state

    // Then
    #expect(state.showEmptyState)
  }

  @Test("should add and remove a candidate when it is toggled twice")
  func toggleTwice() async {
    // Given
    stubConversations([Self.directConversation("c1", Self.aliceDid, "Alice")])
    let vm = await loadedViewModel()

    // When
    vm.onCandidateToggled(Self.aliceDid)

    // Then
    #expect(vm.state.selectedDids == [Self.aliceDid])
    #expect(vm.state.selectedCount == 1)

    // When
    vm.onCandidateToggled(Self.aliceDid)

    // Then
    #expect(vm.state.selectedDids.isEmpty)
    #expect(!vm.state.hasSelection)
  }

  @Test("should narrow the visible candidates when a search query is typed")
  func searchNarrows() async {
    // Given
    stubConversations([
      Self.directConversation("c1", Self.aliceDid, "Alice Anderson"),
      Self.directConversation("c2", Self.bobDid, "Bob Brown"),
    ])
    let vm = await loadedViewModel()

    // When: a case-insensitive substring match
    vm.onSearchQueryChanged("ander")

    // Then
    #expect(vm.state.visibleCandidates.map(\.displayName) == ["Alice Anderson"])
    #expect(!vm.state.showNoMatches)

    // When: a query nothing matches
    vm.onSearchQueryChanged("zzz")

    // Then
    #expect(vm.state.showNoMatches)
  }

  @Test("should invite every selected member and open the group chat when all invites succeed")
  func allInvitesSucceed() async {
    // Given
    stubConversations([
      Self.directConversation("c1", Self.aliceDid, "Alice"),
      Self.directConversation("c2", Self.bobDid, "Bob"),
    ])
    groupRepository.stub {
      $0.sendGroupInvite = { _, _, _ in .success(Self.groupInvite(Self.aliceDid)) }
    }
    let vm = await loadedViewModel()
    let log = GroupMembersEventLog(vm)
    vm.onCandidateToggled(Self.aliceDid)
    vm.onCandidateToggled(Self.bobDid)

    // When
    vm.onInviteClicked()
    #expect(await advanceUntilIdle(vm))

    // Then one invite per selected person, then straight to the group chat
    #expect(
      invites() == [
        .sendGroupInvite(
          groupId: Self.groupId, contactPairwiseDid: Self.aliceDid, contactName: "Alice"),
        .sendGroupInvite(
          groupId: Self.groupId, contactPairwiseDid: Self.bobDid, contactName: "Bob"),
      ])
    // Below Maximum the round goes at once, and nothing is stored ahead of it
    #expect(groupRepository.queuedRounds == [])
    #expect(await log.waitFor(count: 1))
    #expect(log.events == [.openGroupChat(groupId: Self.groupId)])

    #expect(!vm.state.isInviting)
    #expect(vm.state.selectedDids.isEmpty)
    #expect(vm.state.failedDids.isEmpty)
  }

  @Test("at Maximum the whole round is stored before the first invite is sent")
  func maximumStoresTheRound() async {
    stubConversations([
      Self.directConversation("c1", Self.aliceDid, "Alice"),
      Self.directConversation("c2", Self.bobDid, "Bob"),
    ])
    groupRepository.stub {
      $0.sendGroupInvite = { _, _, _ in .success(Self.groupInvite(Self.aliceDid)) }
    }
    let vm = await loadedViewModel(anonymity: MaximumOn())
    vm.onCandidateToggled(Self.aliceDid)
    vm.onCandidateToggled(Self.bobDid)

    vm.onInviteClicked()
    #expect(await advanceUntilIdle(vm))

    #expect(groupRepository.queuedRounds == [[Self.aliceDid, Self.bobDid, "after 0"]])
    #expect(invites().count == 2)
  }

  @Test("should still invite the others and stay on the picker when one invite fails")
  func oneInviteFails() async {
    // Given
    stubConversations([
      Self.directConversation("c1", Self.aliceDid, "Alice"),
      Self.directConversation("c2", Self.bobDid, "Bob"),
    ])
    groupRepository.stub {
      $0.sendGroupInvite = { _, did, _ in
        did == Self.aliceDid
          ? .success(Self.groupInvite(Self.aliceDid))
          : .error(.generalError(message: "no route to peer"))
      }
    }
    var vm: GroupMembersViewModel? = await loadedViewModel()
    let log = GroupMembersEventLog(vm!)
    vm!.onCandidateToggled(Self.aliceDid)
    vm!.onCandidateToggled(Self.bobDid)

    // When
    vm!.onInviteClicked()
    #expect(await advanceUntilIdle(vm!))
    let state = vm!.state
    vm = nil

    // Then both chats were told of before any invite, and Bob's failure did not abort Alice's
    #expect(told.withLock { $0.map(\.count) } == [2])
    #expect(
      invites() == [
        .sendGroupInvite(
          groupId: Self.groupId, contactPairwiseDid: Self.aliceDid, contactName: "Alice"),
        .sendGroupInvite(
          groupId: Self.groupId, contactPairwiseDid: Self.bobDid, contactName: "Bob"),
      ])

    #expect(state.failedDids == [Self.bobDid])
    #expect(state.failedNames == ["Bob"])
    // Only the failure stays selected, so pressing Invite again retries exactly that one
    #expect(state.selectedDids == [Self.bobDid])
    #expect(!state.allInvitesFailed)
    #expect(!state.isInviting)

    // And the user is kept on the picker so the failure is readable
    #expect(await log.waitForEnd())
    #expect(log.events.isEmpty)
  }

  @Test("no log line of a failed invite carries a DID, Navia's text or a throwable")
  func noLogLineOfAFailedInvite() async {
    // Given an invite refused with Navia text naming the member
    stubConversations([Self.directConversation("c1", Self.aliceDid, "Alice")])
    groupRepository.stub {
      $0.sendGroupInvite = { _, _, _ in
        .error(.cryptoError(message: "Packing error: unknown recipient \(Self.aliceDid)"))
      }
    }
    let (vm, sink) = await loggedViewModel()
    vm.onCandidateToggled(Self.aliceDid)

    // When
    vm.onInviteClicked()
    #expect(await advanceUntilIdle(vm))

    // Then the failure is logged by type only
    #expect(sink.messages(at: .warning) == ["Group invite failed for one member: CryptoError"])
    #expect(sink.messages.allSatisfy { !$0.contains("did:") && !$0.contains("Packing error") })
  }

  @Test("a refused invite is logged by the refusal's type")
  func refusedInviteIsLoggedByType() async {
    // Given the repository refuses the invite: the creator removed this member
    stubConversations([Self.directConversation("c1", Self.aliceDid, "Alice")])
    groupRepository.stub {
      $0.sendGroupInvite = { _, _, _ in .error(GroupFailure.rejoinRefused.appError) }
    }
    let (vm, sink) = await loggedViewModel()
    vm.onCandidateToggled(Self.aliceDid)

    // When
    vm.onInviteClicked()
    #expect(await advanceUntilIdle(vm))

    // Then the type says what happened
    #expect(sink.messages(at: .warning) == ["Group invite failed for one member: RejoinRefused"])
  }

  @Test("with no connection the first invite stops the fan-out, fails them all and says why")
  func noConnectionStopsTheFanOut() async {
    // Given two members and a socket that stays down
    stubConversations([
      Self.directConversation("c1", Self.aliceDid, "Alice"),
      Self.directConversation("c2", Self.bobDid, "Bob"),
    ])
    socket.connected = false
    let vm = await loadedViewModel()
    vm.onCandidateToggled(Self.aliceDid)
    vm.onCandidateToggled(Self.bobDid)

    // When
    vm.onInviteClicked()
    #expect(await advanceUntilIdle(vm))

    // Then Bob was not tried: one wait for the connection, and both stay selected to retry
    #expect(socket.calls.count == 1)
    #expect(invites().isEmpty)
    #expect(vm.state.failedDids == [Self.aliceDid, Self.bobDid])
    #expect(vm.state.allInvitesFailed)
    #expect(vm.error?.kind == .actionFailed)
  }

  @Test("a cancelled invite is not counted as a failure and stops the fan-out")
  func cancelledInviteStopsTheFanOut() async {
    // Given two members, and the first invite is cancelled
    stubConversations([
      Self.directConversation("c1", Self.aliceDid, "Alice"),
      Self.directConversation("c2", Self.bobDid, "Bob"),
    ])
    groupRepository.stub {
      $0.sendGroupInvite = { _, did, _ in
        did == Self.aliceDid
          ? .error(.generalError(message: "Cancelled", cause: CancellationError()))
          : .success(Self.groupInvite(Self.bobDid))
      }
    }
    let (vm, sink) = await loggedViewModel()
    vm.onCandidateToggled(Self.aliceDid)
    vm.onCandidateToggled(Self.bobDid)

    // When
    vm.onInviteClicked()
    #expect(await advanceUntilIdle(vm))

    // Then the cancellation ends the work: no member is marked failed and no later invite runs
    #expect(vm.state.failedDids.isEmpty)
    #expect(!vm.state.allInvitesFailed)
    #expect(!vm.state.isInviting)
    #expect(
      invites() == [
        .sendGroupInvite(
          groupId: Self.groupId, contactPairwiseDid: Self.aliceDid, contactName: "Alice")
      ])
    #expect(sink.messages(at: .warning).isEmpty)
  }

  @Test("should flag a total failure when no invite gets through")
  func totalFailure() async {
    // Given
    stubConversations([Self.directConversation("c1", Self.aliceDid, "Alice")])
    groupRepository.stub {
      $0.sendGroupInvite = { _, _, _ in .error(.generalError(message: "offline")) }
    }
    var vm: GroupMembersViewModel? = await loadedViewModel()
    let log = GroupMembersEventLog(vm!)
    vm!.onCandidateToggled(Self.aliceDid)

    // When
    vm!.onInviteClicked()
    #expect(await advanceUntilIdle(vm!))
    let state = vm!.state
    vm = nil

    // Then
    #expect(state.allInvitesFailed)
    #expect(state.failedDids == [Self.aliceDid])
    #expect(await log.waitForEnd())
    #expect(log.events.isEmpty)
  }

  @Test("should open the group chat without inviting anyone when skipped")
  func skipOpensChat() async {
    // Given
    stubConversations([Self.directConversation("c1", Self.aliceDid, "Alice")])
    let vm = await loadedViewModel()
    let log = GroupMembersEventLog(vm)

    // When
    vm.onSkipClicked()
    #expect(await advanceUntilIdle(vm))

    // Then
    #expect(await log.waitFor(count: 1))
    #expect(log.events == [.openGroupChat(groupId: Self.groupId)])
    #expect(invites().isEmpty)
  }

  @Test("should replace the previous collection rather than stack one when retried")
  func retryReplacesCollection() async {
    // Given a hot source, like the database-backed stream in production: it never ends
    let source = HotConversations([Self.directConversation("c1", Self.aliceDid, "Alice")])
    getConversations.stub(answer: { source.stream() })
    let vm = makeViewModel()
    vm.onAppear()
    #expect(await waitUntil { !vm.state.isLoading })
    #expect(source.subscriptionCount == 1)

    // When the user retries twice
    vm.onRetryLoad()
    #expect(await waitUntil { !vm.state.isLoading && source.subscriptionCount == 1 })
    vm.onRetryLoad()
    #expect(await waitUntil { !vm.state.isLoading && source.subscriptionCount == 1 })

    // Then each retry cancelled the collector before it before starting a new one
    #expect(getConversations.callCount == 3)
    #expect(source.subscriptionCount == 1, "Every retry must cancel the previous collection")

    // And the surviving collector is the live one
    source.value = [
      Self.directConversation("c1", Self.aliceDid, "Alice"),
      Self.directConversation("c2", Self.bobDid, "Bob"),
    ]
    #expect(
      await waitUntil {
        vm.state.candidates.map(\.pairwiseDid) == [Self.aliceDid, Self.bobDid]
      })
    source.finish()
  }

  @Test("should mark people who already have an invite and still let them be picked")
  func invitedStillPickable() async {
    // Given Bob was already invited to this group
    stubStanding(GroupInviteStanding(invitedPairwiseDids: [Self.bobDid]))
    stubConversations([
      Self.directConversation("c1", Self.aliceDid, "Alice"),
      Self.directConversation("c2", Self.bobDid, "Bob"),
    ])
    let vm = await loadedViewModel()

    // Then he stays visible so he is still findable, but flagged
    let state = vm.state
    #expect(state.candidates.map(\.pairwiseDid) == [Self.aliceDid, Self.bobDid])
    #expect(state.isAlreadyInvited(Self.bobDid))
    #expect(!state.isAlreadyInvited(Self.aliceDid))

    // When the user taps him anyway
    vm.onCandidateToggled(Self.bobDid)

    // Then the tap selects him, to send the same invite again
    #expect(vm.state.selectedDids == [Self.bobDid])
  }

  @Test("should do nothing visible when an invite is sent again within the minute")
  func resendTooSoonIsSilent() async {
    // Given Bob already has an invite and the resend is refused as too soon
    stubStanding(GroupInviteStanding(invitedPairwiseDids: [Self.bobDid]))
    stubConversations([Self.directConversation("c2", Self.bobDid, "Bob")])
    groupRepository.stub {
      $0.sendGroupInvite = { _, _, _ in .error(GroupFailure.resendTooSoon.appError) }
    }
    let vm = await loadedViewModel()
    vm.onCandidateToggled(Self.bobDid)

    // When
    vm.onInviteClicked()
    #expect(await waitUntil { !vm.state.isInviting })

    // Then no failure mark, and the picker stays where it is
    #expect(vm.state.failedDids.isEmpty)
    #expect(vm.state.selectedDids.isEmpty)
    #expect(!vm.state.allInvitesFailed)
  }

  @Test("should show a current member as already in the group")
  func memberInGroup() async {
    // Given Bob is a current member of this group
    stubStanding(GroupInviteStanding(memberPairwiseDids: [Self.bobDid]))
    stubConversations([
      Self.directConversation("c1", Self.aliceDid, "Alice"),
      Self.directConversation("c2", Self.bobDid, "Bob"),
    ])
    let vm = await loadedViewModel()

    // Then he stays visible, flagged as a member rather than as somebody we invited
    let state = vm.state
    #expect(state.candidates.map(\.pairwiseDid) == [Self.aliceDid, Self.bobDid])
    #expect(state.isAlreadyInGroup(Self.bobDid))
    #expect(!state.isAlreadyInvited(Self.bobDid))
    #expect(!state.isAlreadyInGroup(Self.aliceDid))

    // When the user taps him anyway
    vm.onCandidateToggled(Self.bobDid)

    // Then the tap is inert
    #expect(vm.state.selectedDids.isEmpty)
  }

  @Test("should drop a restored selection of somebody already in the group")
  func restoredMemberDropped() async {
    // Given Bob was selected before the picker was built again, and turns out to be in the group
    stubStanding(GroupInviteStanding(memberPairwiseDids: [Self.bobDid]))
    stubConversations([Self.directConversation("c2", Self.bobDid, "Bob")])

    // When
    let vm = await loadedViewModel(savedState: GroupMembersSavedState(selectedDids: [Self.bobDid]))

    // Then "Invite" cannot send him a second way in
    #expect(vm.state.selectedDids.isEmpty)
  }

  @Test("should mark a member the creator removed as not pickable")
  func removedNotPickable() async {
    // Given the group's creator removed Bob, and we are not the creator
    stubStanding(GroupInviteStanding(removedPairwiseDids: [Self.bobDid]))
    stubConversations([
      Self.directConversation("c1", Self.aliceDid, "Alice"),
      Self.directConversation("c2", Self.bobDid, "Bob"),
    ])
    let vm = await loadedViewModel()

    // Then he stays visible, flagged with why, and neither invited nor a member
    let state = vm.state
    #expect(state.candidates.map(\.pairwiseDid) == [Self.aliceDid, Self.bobDid])
    #expect(state.isRemovedByCreator(Self.bobDid))
    #expect(!state.isAlreadyInvited(Self.bobDid))
    #expect(!state.isAlreadyInGroup(Self.bobDid))
    #expect(!state.isPickable(Self.bobDid))
    #expect(state.isPickable(Self.aliceDid))

    // When the user taps him anyway
    vm.onCandidateToggled(Self.bobDid)
    vm.onInviteClicked()
    #expect(await advanceUntilIdle(vm))

    // Then the tap is inert, and nothing is sent to him
    #expect(vm.state.selectedDids.isEmpty)
    #expect(invites().isEmpty)
  }

  @Test("should drop a restored selection of somebody the creator removed")
  func restoredRemovedDropped() async {
    // Given Bob was selected before the picker was built again, and the creator has removed him
    // since
    stubStanding(GroupInviteStanding(removedPairwiseDids: [Self.bobDid]))
    stubConversations([Self.directConversation("c2", Self.bobDid, "Bob")])

    // When
    let vm = await loadedViewModel(savedState: GroupMembersSavedState(selectedDids: [Self.bobDid]))

    // Then
    #expect(vm.state.selectedDids.isEmpty)
  }

  @Test("should offer a contact nothing marks, like a member who left, for a fresh invite")
  func leftMemberOfferedFreshInvite() async {
    // Given Bob left the group: the standing marks nobody
    stubConversations([Self.directConversation("c2", Self.bobDid, "Bob")])
    groupRepository.stub {
      $0.sendGroupInvite = { _, _, _ in .success(Self.groupInvite(Self.bobDid)) }
    }
    let vm = await loadedViewModel()
    #expect(vm.state.isPickable(Self.bobDid))

    // When
    vm.onCandidateToggled(Self.bobDid)
    vm.onInviteClicked()
    #expect(await advanceUntilIdle(vm))

    // Then
    #expect(
      invites() == [
        .sendGroupInvite(groupId: Self.groupId, contactPairwiseDid: Self.bobDid, contactName: "Bob")
      ])
  }

  @Test("should mark a member as invited once their invite succeeds")
  func invitedAfterSuccess() async {
    // Given
    stubConversations([Self.directConversation("c1", Self.aliceDid, "Alice")])
    groupRepository.stub {
      $0.sendGroupInvite = { _, _, _ in .success(Self.groupInvite(Self.aliceDid)) }
    }
    let vm = await loadedViewModel()
    vm.onCandidateToggled(Self.aliceDid)

    // When
    vm.onInviteClicked()
    #expect(await advanceUntilIdle(vm))

    // Then re-entering the picker from the chat header will not offer them again
    #expect(vm.state.isAlreadyInvited(Self.aliceDid))
  }

  @Test("should still show candidates when the standing lookup fails")
  func candidatesWhenStandingFails() async {
    // Given the lookup is a hint, not a precondition
    groupRepository.stub { $0.getInviteStanding = { _ in throw TestFailure("db closed") } }
    stubConversations([Self.directConversation("c1", Self.aliceDid, "Alice")])

    // When
    let state = await loadedViewModel().state

    // Then
    #expect(state.candidates.map(\.pairwiseDid) == [Self.aliceDid])
    #expect(!state.loadFailed)
    #expect(state.invitedDids.isEmpty)
    #expect(state.memberDids.isEmpty)
    #expect(state.removedDids.isEmpty)
  }

  @Test("should open the group and say who sent them once the main device sent the invites")
  func sentByTheMainDevice() async {
    stubConversations([Self.directConversation("c1", Self.aliceDid, "Alice")])
    groupRepository.stub {
      $0.sendGroupInvite = { _, _, _ in .error(GroupFailure.doneOnMainDevice.appError) }
    }
    let vm = await loadedViewModel()
    var notices = vm.notices.makeAsyncIterator()
    vm.onCandidateToggled(Self.aliceDid)
    vm.onInviteClicked()
    #expect(await advanceUntilIdle(vm))

    #expect(await notices.next() == .groupInviteSentByMainDevice)
    #expect(vm.state.failedDids.isEmpty && vm.state.selectedDids.isEmpty)
  }

  @Test(
    "should stop at the first invite the main device cannot take, with every one still picked",
    arguments: [
      (GroupFailure.mainDeviceOutdated, "main_device_outdated"),
      (.inviteOnMainDevice, "group_invite_from_main_device"),
      (.deviceClocksDiffer, "device_clocks_differ"),
    ])
  func mainDeviceAway(failure: GroupFailure, text: String) async {
    stubConversations([
      Self.directConversation("c1", Self.aliceDid, "Alice"),
      Self.directConversation("c2", Self.bobDid, "Bob"),
    ])
    groupRepository.stub {
      $0.sendGroupInvite = { _, _, _ in .error(failure.appError) }
    }
    let vm = await loadedViewModel()
    vm.onCandidateToggled(Self.aliceDid)
    vm.onCandidateToggled(Self.bobDid)
    vm.onInviteClicked()
    #expect(await advanceUntilIdle(vm))

    #expect(invites().count == 1)
    #expect(vm.state.failedDids == [Self.aliceDid, Self.bobDid])
    guard case .actionFailed(_, let messageKey, _)? = vm.error else {
      Issue.record("The person is told nothing")
      return
    }
    #expect(messageKey == text)
  }

  // MARK: Fixtures

  private func makeViewModel(
    savedState: GroupMembersSavedState = GroupMembersSavedState(),
    anonymity: (any MaximumAnonymityRepository)? = nil, sameMembersAs: String? = nil
  ) -> GroupMembersViewModel {
    GroupMembersViewModel(
      groupId: Self.groupId,
      sameMembersAs: sameMembersAs,
      getGroupMembersUseCase: GetGroupMembersUseCase(groupRepository: groupRepository),
      getConversationsUseCase: getConversations,
      getGroupInviteStandingUseCase: GetGroupInviteStandingUseCase(
        groupRepository: groupRepository),
      sendGroupInviteUseCase: SendGroupInviteUseCase(
        groupRepository: groupRepository,
        requireConnection: RequireConnectionUseCase(
          webSocketRepository: socket, anonymity: anonymity)),
      savedState: savedState, spread: { [told] ids in told.withLock { $0.append(ids) } })
  }

  /// A view model whose screen has appeared and settled: Android's `viewModel()` followed by
  /// `advanceUntilIdle()`.
  private func loadedViewModel(
    savedState: GroupMembersSavedState = GroupMembersSavedState(),
    anonymity: (any MaximumAnonymityRepository)? = nil
  ) async -> GroupMembersViewModel {
    let vm = makeViewModel(savedState: savedState, anonymity: anonymity)
    vm.onAppear()
    #expect(await advanceUntilIdle(vm))
    return vm
  }

  /// A view model that writes to a sink the test reads, appeared and settled.
  private func loggedViewModel() async -> (GroupMembersViewModel, RecordingLogSink) {
    let sink = RecordingLogSink()
    let vm = BaseViewModel.$testLogSink.withValue(sink) { makeViewModel() }
    vm.onAppear()
    #expect(await advanceUntilIdle(vm))
    return (vm, sink)
  }

  /// The conversation list, each call a stream of it alone, as Android's `flowOf`.
  private func stubConversations(_ conversations: [Conversation]) {
    getConversations.stub(answer: { TestStreams.of(conversations) })
  }

  private func stubStanding(_ standing: GroupInviteStanding) {
    groupRepository.stub { $0.getInviteStanding = { _ in standing } }
  }

  /// The invites sent, in order.
  private func invites() -> [FakeGroupRepository.Call] {
    groupRepository.calls.filter { if case .sendGroupInvite = $0 { true } else { false } }
  }

  private nonisolated static func directConversation(
    _ id: String, _ otherDid: String, _ otherName: String, status: ConversationStatus = .active
  ) -> Conversation {
    Conversation(
      id: id,
      name: nil,
      participants: [
        Participant(
          userId: otherDid, displayName: otherName, avatarUrl: nil, role: .member, joinedAt: 0,
          isCurrentUser: false),
        Participant(
          userId: "did:peer:me", displayName: "Me", avatarUrl: nil, role: .member, joinedAt: 0,
          isCurrentUser: true),
      ],
      lastMessage: nil,
      unreadCount: 0,
      isPinned: false,
      createdAt: 0,
      updatedAt: 0,
      type: .direct,
      status: status,
      avatarUrl: nil)
  }

  private nonisolated static func groupConversation(_ id: String, _ name: String) -> Conversation {
    Conversation(
      id: id, name: name, participants: [], lastMessage: nil, unreadCount: 0, isPinned: false,
      createdAt: 0, updatedAt: 0, type: .group, status: .active, avatarUrl: nil)
  }

  private nonisolated static func groupInvite(_ inviteeDid: String) -> GroupInvite {
    GroupInvite(
      id: "invite-\(inviteeDid)", groupId: groupId, inviteeContactId: inviteeDid,
      inviterGroupDid: "did:peer:my-group-did", nonce: "nonce", contactName: "Someone",
      createdAt: 0, status: .pending)
  }
}

/// Every event the picker sends from the moment the log is made: Android's verified
/// `NavigationHandler`. The log ends when the view model goes, which finishes its events, so a test
/// that lets the view model go sees every event it sent.
@MainActor
final class GroupMembersEventLog {
  private(set) var events: [GroupMembersEvent] = []
  private(set) var isFinished = false

  init(_ viewModel: GroupMembersViewModel) {
    let stream = viewModel.events
    Task { @MainActor in
      for await event in stream {
        self.events.append(event)
      }
      self.isFinished = true
    }
  }

  /// Waits until `count` events are in the log.
  func waitFor(count: Int) async -> Bool {
    await waitUntil { events.count >= count }
  }

  /// Waits for the log to end, after the test has let the view model go.
  func waitForEnd() async -> Bool {
    await waitUntil { isFinished }
  }
}

/// A conversation list that stays open, as Android's `MutableStateFlow`: each subscriber gets the
/// current list, then each change, and counts as subscribed until it stops reading.
final class HotConversations: Sendable {
  private struct State: Sendable {
    var value: [Conversation]
    var nextID = 0
    var subscribers: [Int: AsyncThrowingStream<[Conversation], any Error>.Continuation] = [:]
  }

  private let state: OSAllocatedUnfairLock<State>

  init(_ value: [Conversation]) {
    state = OSAllocatedUnfairLock(initialState: State(value: value))
  }

  /// `MutableStateFlow.subscriptionCount`.
  var subscriptionCount: Int { state.withLock { $0.subscribers.count } }

  /// The current list; setting one hands it to every subscriber.
  var value: [Conversation] {
    get { state.withLock { $0.value } }
    set {
      state.withLock { state in
        state.value = newValue
        for subscriber in state.subscribers.values { subscriber.yield(newValue) }
      }
    }
  }

  /// A new subscription: the current list first, then each change.
  func stream() -> AsyncThrowingStream<[Conversation], any Error> {
    let (stream, continuation) = AsyncThrowingStream.makeStream(
      of: [Conversation].self, throwing: (any Error).self, bufferingPolicy: .bufferingNewest(1))
    let id = state.withLock { state in
      defer { state.nextID += 1 }
      state.subscribers[state.nextID] = continuation
      continuation.yield(state.value)
      return state.nextID
    }
    continuation.onTermination = { [weak self] _ in
      _ = self?.state.withLock { $0.subscribers.removeValue(forKey: id) }
    }
    return stream
  }

  /// Ends every subscription.
  func finish() {
    for subscriber in state.withLock({ Array($0.subscribers.values) }) { subscriber.finish() }
  }
}

private struct MaximumOn: MaximumAnonymityRepository {
  var isOn: Bool { true }
  func observe() -> AsyncStream<Bool> { AsyncStream { $0.yield(true) } }
}
