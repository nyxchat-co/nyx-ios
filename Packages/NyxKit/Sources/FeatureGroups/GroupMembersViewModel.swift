import NyxDomain
import NyxFoundation
import NyxL10n
import Observation

/// The navigation the member picker asks for, which the composition root carries out: where
/// Android's view model calls its `NavigationHandler` itself.
public enum GroupMembersEvent: Hashable, Sendable {
  /// Leave the picker: `navigationHandler.navigateUp()`.
  case navigateBack
  /// Open the group chat in place of the picker, so backing out of the chat does not land in the
  /// picker again: `navigate(Destinations.chatRoute(groupId))` popping `GROUP_MEMBERS_ROUTE`
  /// inclusive, single top.
  case openGroupChat(groupId: String)
}

/// What Android keeps of the picker in its `SavedStateHandle`: the search query
/// (`group_members_search_query`) and the selection (`group_members_selected_dids`).
///
/// Android keeps them across a recreation inside the process and across a process death, restored
/// with the back stack. iOS keeps its view models through a rotation; the composition root that
/// builds a new `GroupMembersViewModel` for the same picker passes the one
/// `GroupMembersSavedState` it holds, so the query and the selection survive that. Nothing writes
/// it to disk, so a process death loses them here.
///
/// Its description gives the counts only: the selection holds contacts' pairwise DIDs.
@MainActor
public final class GroupMembersSavedState: CustomStringConvertible {
  /// `group_members_search_query`: the query, or nil before one was typed.
  public var searchQuery: String?
  /// `group_members_selected_dids`: the pairwise DIDs selected, or nil before anything was.
  public var selectedDids: [String]?

  public init(searchQuery: String? = nil, selectedDids: [String]? = nil) {
    self.searchQuery = searchQuery
    self.selectedDids = selectedDids
  }

  public nonisolated var description: String { "GroupMembersSavedState" }
}

/// Drives the group member picker.
///
/// Lists the people the user already has a one-to-one chat with, lets them pick several, and fans
/// an invite out to each. One failing invite does not abort the others: the failures are reported
/// per person and stay selected so a retry only re-sends those.
///
/// Android loads in the view model's `init`. Here it loads when the screen first appears
/// (`onAppear()`) and building the view model does nothing: SwiftUI runs a screen's initializer on
/// every evaluation of its parent and keeps only the first `@State` value.
@MainActor
@Observable
public final class GroupMembersViewModel: BaseViewModel {
  public private(set) var state: GroupMembersUiState

  /// The group the picker invites to: Android's `groupId` navigation argument (`ARG_GROUP_ID`).
  public let groupId: String

  /// For a new group with another's members: that group, whose members we have a chat with start out
  /// picked.
  private let sameMembersAs: String?
  private let getGroupMembersUseCase: GetGroupMembersUseCase?

  private let getConversationsUseCase:
    any NoParamsUseCase<AsyncThrowingStream<[Conversation], any Error>>
  private let getGroupInviteStandingUseCase: GetGroupInviteStandingUseCase
  private let sendGroupInviteUseCase: SendGroupInviteUseCase
  private let savedState: GroupMembersSavedState
  private let eventSource = ViewModelEvents<GroupMembersEvent>()
  private let noticeSource = ViewModelEvents<L10nKey>()

  /// Live collection of the conversation list; cancelled and replaced on every retry.
  @ObservationIgnored private var candidatesJob: Task<Void, Never>?

  /// Told the chats the invites go to before any is sent.
  @ObservationIgnored private let spread: @Sendable ([String]) async -> Void

  /// Whether the screen has appeared, so the candidates have started loading.
  @ObservationIgnored private var hasAppeared = false

  /// `savedState` restores the query and the selection of this picker; a new one by default.
  public init(
    groupId: String,
    sameMembersAs: String? = nil,
    getGroupMembersUseCase: GetGroupMembersUseCase? = nil,
    getConversationsUseCase: any NoParamsUseCase<AsyncThrowingStream<[Conversation], any Error>>,
    getGroupInviteStandingUseCase: GetGroupInviteStandingUseCase,
    sendGroupInviteUseCase: SendGroupInviteUseCase,
    savedState: GroupMembersSavedState = GroupMembersSavedState(),
    globalErrorHandler: (any ErrorHandler)? = nil,
    spread: @escaping @Sendable ([String]) async -> Void = { _ in }
  ) {
    self.groupId = groupId
    self.sameMembersAs = sameMembersAs
    self.getGroupMembersUseCase = getGroupMembersUseCase
    self.getConversationsUseCase = getConversationsUseCase
    self.getGroupInviteStandingUseCase = getGroupInviteStandingUseCase
    self.sendGroupInviteUseCase = sendGroupInviteUseCase
    self.savedState = savedState
    self.spread = spread
    state = GroupMembersUiState(
      groupId: groupId,
      searchQuery: savedState.searchQuery ?? "",
      selectedDids: Set(savedState.selectedDids ?? []),
      contactsOnly: sameMembersAs != nil)
    super.init(logCategory: .groups, globalErrorHandler: globalErrorHandler)
  }

  /// The picker's navigation. Each read subscribes anew; an event sent with no subscriber is
  /// dropped, as Android's navigation call goes nowhere with no screen.
  public var events: AsyncStream<GroupMembersEvent> { eventSource.stream }

  /// What the screen shows as a notice: the main device sent the invites.
  public var notices: AsyncStream<L10nKey> { noticeSource.stream }

  /// The screen has appeared: starts loading the candidates the first time, as Android's `init`
  /// does, and does nothing on later calls.
  public func onAppear() {
    guard !hasAppeared else { return }
    hasAppeared = true
    loadCandidates()
  }

  /// Observes the conversation list and keeps the invitable DIRECT chats in state.
  ///
  /// The conversation stream is backed by the database and never ends, so the collector is held
  /// in `candidatesJob` and cancelled before relaunching: otherwise every retry would stack one
  /// more live collection on top of the last.
  private func loadCandidates() {
    candidatesJob?.cancel()
    state.isLoading = true
    state.loadFailed = false

    candidatesJob = launchWithErrorHandling(showGlobalBanner: false) { [self] in
      do {
        try await refreshInviteStanding()
        try await collectCandidates(startingWith: chatsToStartWith())
      } catch is CancellationError {
        // Expected when a retry supersedes this collection
        throw CancellationError()
      } catch {
        handleError(error, showGlobalBanner: false)
        state.isLoading = false
        state.loadFailed = true
      }
    }
  }

  /// Loads who is already in the group, who already has an invite waiting, and who the group's
  /// creator removed.
  ///
  /// A failure here only costs those hints, so the lookup degrades to nobody marked rather than
  /// failing the whole screen. The repository still refuses to invite back a member the creator
  /// removed when anybody else asks.
  private func refreshInviteStanding() async throws {
    let standing: GroupInviteStanding
    do {
      standing = try await getGroupInviteStandingUseCase(groupId: groupId)
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      // The type only: the failure may carry identifiers
      log.warning(
        "Could not load where the contacts stand in the group: \(errorTypeName(error))")
      standing = GroupInviteStanding()
    }
    try Task.checkCancellation()
    state.invitedDids = standing.invitedPairwiseDids
    state.memberDids = standing.memberPairwiseDids
    state.removedDids = standing.removedPairwiseDids
  }

  /// Our chats with the members of `sameMembersAs`, picked once: empty for any other picker, and
  /// once a selection was made, so that somebody the person unpicked stays unpicked.
  private func chatsToStartWith() async throws -> Set<CodeUnitKey> {
    guard let sameMembersAs, savedState.selectedDids == nil, let getGroupMembersUseCase else {
      return []
    }
    do {
      for try await members in getGroupMembersUseCase(groupId: sameMembersAs) {
        return Set(members.compactMap { $0.chatId.map(CodeUnitKey.init) })
      }
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      // The type only, as above: the person picks by hand
      log.warning("Could not load the members to start with: \(errorTypeName(error))")
    }
    return []
  }

  private func collectCandidates(startingWith: Set<CodeUnitKey>) async throws {
    var toPick = startingWith
    do {
      for try await conversations in try await getConversationsUseCase() {
        try Task.checkCancellation()
        let candidates = conversations.compactMap(Self.candidate(of:))
        let known = Set(candidates.map { CodeUnitKey($0.pairwiseDid) })
        let picked = candidates.filter { toPick.contains(CodeUnitKey($0.conversationId)) }
          .map(\.pairwiseDid)
        if !picked.isEmpty {
          toPick = []
          savedState.selectedDids = picked
        }
        let current = state
        state.isLoading = false
        state.loadFailed = false
        state.candidates = candidates
        // Drop selections whose conversation disappeared while we were away, anyone who has
        // since been invited from another device, anyone we know is already in the group, and
        // anyone only the creator may invite back.
        state.selectedDids = current.selectedDids.union(picked).filter {
          known.contains(CodeUnitKey($0)) && current.isPickable($0)
        }
      }
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      log.warning("Failed to load conversations for the member picker: \(errorTypeName(error))")
      state.isLoading = false
      state.loadFailed = true
    }
  }

  /// A conversation is invitable when it is an active one-to-one chat with a reachable peer.
  private static func candidate(of conversation: Conversation) -> MemberCandidate? {
    guard conversation.type == .direct, conversation.status == .active,
      let other = conversation.getOtherParticipant(), !KotlinText.isBlank(other.userId)
    else { return nil }
    return MemberCandidate(
      conversationId: conversation.id, pairwiseDid: other.userId,
      displayName: conversation.displayName, ownName: other.displayName,
      picture: conversation.pictureRef)
  }

  public func onSearchQueryChanged(_ query: String) {
    savedState.searchQuery = query
    state.searchQuery = query
  }

  /// Adds or removes a person from the selection.
  public func onCandidateToggled(_ pairwiseDid: String) {
    guard state.isPickable(pairwiseDid) else { return }
    var updated = state.selectedDids
    if state.isSelected(pairwiseDid) {
      updated = updated.filter { !KotlinText.equals($0, pairwiseDid) }
    } else {
      updated.insert(pairwiseDid)
    }
    savedState.selectedDids = Array(updated)
    state.selectedDids = updated
    // A fresh toggle clears the previous attempt's failure banner
    state.failedDids = state.failedDids.filter { !KotlinText.equals($0, pairwiseDid) }
    state.allInvitesFailed = false
  }

  /// Sends one invite per selected person.
  ///
  /// Every invite is attempted even if earlier ones fail, but for one that finds no connection, or
  /// no main device to send it: the rest are marked failed with it and a banner says so. When all of
  /// them land the picker is replaced by the group chat; otherwise we stay put so the failures are
  /// readable and retryable.
  public func onInviteClicked() {
    let current = state
    let selected = current.candidates.filter { current.isSelected($0.pairwiseDid) }
    if selected.isEmpty || current.isInviting { return }

    state.isInviting = true
    state.failedDids = []
    state.allInvitesFailed = false

    launchWithErrorHandling { [self] in
      var failed: Set<String> = []
      // Invites sent again less than a minute ago, or to a member already: nothing went out, and
      // nothing failed
      var tooSoon: Set<String> = []
      var sentByMain = false
      // All are stored before the first leaves: a round the app is closed in is finished later
      await sendGroupInviteUseCase.queue(
        groupId: groupId,
        invites: selected.map { (contactPairwiseDid: $0.pairwiseDid, contactName: $0.ownName) })
      await spread(selected.map(\.conversationId))
      for (index, candidate) in selected.enumerated() {
        let result = await sendGroupInviteUseCase(
          groupId: groupId, contactPairwiseDid: candidate.pairwiseDid,
          contactName: candidate.ownName)
        if case .success = result { continue }
        if result.isNothingToSend {
          tooSoon.insert(candidate.pairwiseDid)
          continue
        }
        if result.groupFailure == .doneOnMainDevice {
          sentByMain = true
          continue
        }
        // A cancellation ends the fan-out; it is not a failed invite
        if case .error(let error) = result, error.cause is CancellationError {
          state.isInviting = false
          throw CancellationError()
        }
        // The name is relationship metadata; the failure's type is what we log
        if case .error(let error) = result {
          log.warning("Group invite failed for one member: \(errorTypeName(error))")
        } else {
          log.warning("Group invite failed for one member")
        }
        failed.insert(candidate.pairwiseDid)
        if let stop = Self.stop(of: result.groupFailure) {
          // None of the others can go either, and the person is told why rather than left to read
          // it from the failed marks
          failed.formUnion(selected[index...].map(\.pairwiseDid))
          handleError(stop)
          break
        }
      }

      let invited = selected.map(\.pairwiseDid).filter {
        !GroupMembersUiState.contains(failed, $0) && !GroupMembersUiState.contains(tooSoon, $0)
      }

      state.isInviting = false
      if sentByMain { noticeSource.send(.groupInviteSentByMainDevice) }
      state.invitedDids.formUnion(invited)
      if failed.isEmpty && invited.isEmpty {
        state.selectedDids = []
        savedState.selectedDids = []
      } else if failed.isEmpty {
        state.selectedDids = []
        savedState.selectedDids = []
        openGroupChat()
      } else {
        savedState.selectedDids = Array(failed)
        // Keep only the failures selected so "Invite" retries exactly those
        state.selectedDids = failed
        state.failedDids = failed
        state.allInvitesFailed = failed.count == selected.count - tooSoon.count
      }
    }
  }

  /// What the person is told when `failure` stops the rest of the invites too, nil when they go on.
  private static func stop(of failure: GroupFailure?) -> AppError? {
    switch failure {
    case .socketNotConnected: RequireConnectionUseCase.needsConnection
    case .mainDeviceAway:
      .actionFailed(
        message: "The main device is away", messageKey: L10nKey.wordCodeErrorMainDevice.rawValue)
    case .mainDeviceOutdated:
      .actionFailed(
        message: "The main device is outdated", messageKey: L10nKey.mainDeviceOutdated.rawValue)
    case .inviteOnMainDevice:
      .actionFailed(
        message: "Only the main device invites at Maximum",
        messageKey: L10nKey.groupInviteFromMainDevice.rawValue)
    case .deviceClocksDiffer:
      .actionFailed(
        message: "The clocks of the devices differ",
        messageKey: L10nKey.deviceClocksDiffer.rawValue)
    default: nil
    }
  }

  /// Leaves the picker for the group chat without inviting anyone else.
  public func onSkipClicked() {
    openGroupChat()
  }

  public func onBackClicked() {
    eventSource.send(.navigateBack)
  }

  public func onRetryLoad() {
    loadCandidates()
  }

  /// Opens the group chat and drops the picker from the back stack: backing out of the chat should
  /// not land the user in the picker again.
  private func openGroupChat() {
    if KotlinText.isBlank(groupId) {
      eventSource.send(.navigateBack)
      return
    }
    eventSource.send(.openGroupChat(groupId: groupId))
  }
}
