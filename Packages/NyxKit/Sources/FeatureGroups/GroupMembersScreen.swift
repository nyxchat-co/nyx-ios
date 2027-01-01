import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI

/// Which of its states the picker draws, in Android's order: loading, then the load failure, then
/// the empty state, then no matches for the query, then the list.
enum GroupMembersRenderPath: Hashable {
  case loading
  case loadFailed
  case empty
  case noMatches
  case list

  init(_ state: GroupMembersUiState) {
    self =
      if state.isLoading {
        .loading
      } else if state.loadFailed {
        .loadFailed
      } else if state.showEmptyState {
        .empty
      } else if state.showNoMatches {
        .noMatches
      } else {
        .list
      }
  }
}

/// The texts of the picker's footer: the failure of the last attempt, if any, and the invite
/// button's label.
enum GroupMembersFooterText {
  /// "None of the invites…" when every invite failed, the names of the failed ones when only some
  /// did, nil otherwise.
  static func failureMessage(_ state: GroupMembersUiState) -> String? {
    if state.allInvitesFailed { return L10n.string(.groupMembersPickerAllFailed) }
    if !state.failedDids.isEmpty {
      return L10n.string(
        .groupMembersPickerPartialFailure, state.failedNames.joined(separator: ", "))
    }
    return nil
  }

  /// "Invite (n)" while something is selected, "Invite" otherwise.
  static func inviteLabel(_ state: GroupMembersUiState) -> String {
    state.hasSelection
      ? L10n.plural(.groupMembersPickerInviteCount, count: state.selectedCount)
      : L10n.string(.groupMembersPickerInvite)
  }
}

/// The group member picker.
///
/// The screen keeps the first view model it is given and loads it as it first appears
/// (`GroupMembersViewModel.onAppear()`, Android's `init`). Its navigation goes to `onEvent`, where
/// the composition root carries it out.
public struct GroupMembersScreen: View {
  @State private var viewModel: GroupMembersViewModel
  @Environment(\.inAppNotifier) private var notifier
  private let onEvent: @MainActor (GroupMembersEvent) -> Void

  public init(
    viewModel: GroupMembersViewModel, onEvent: @escaping @MainActor (GroupMembersEvent) -> Void
  ) {
    _viewModel = State(initialValue: viewModel)
    self.onEvent = onEvent
  }

  public var body: some View {
    let viewModel = viewModel
    GroupMembersContent(
      state: viewModel.state,
      onBackClick: { viewModel.onBackClicked() },
      onSearchQueryChange: { viewModel.onSearchQueryChanged($0) },
      onCandidateToggle: { viewModel.onCandidateToggled($0) },
      onInviteClick: { viewModel.onInviteClicked() },
      onSkipClick: { viewModel.onSkipClicked() },
      onRetryClick: { viewModel.onRetryLoad() }
    )
    .onAppear { viewModel.onAppear() }
    .task {
      for await event in viewModel.events {
        onEvent(event)
      }
    }
    .task {
      for await notice in viewModel.notices { notifier?.show(.success, notice) }
    }
  }
}

/// Stateless body of `GroupMembersScreen`.
struct GroupMembersContent: View {
  let state: GroupMembersUiState
  let onBackClick: () -> Void
  let onSearchQueryChange: @MainActor (String) -> Void
  let onCandidateToggle: (String) -> Void
  let onInviteClick: () -> Void
  let onSkipClick: () -> Void
  let onRetryClick: () -> Void

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    VStack(alignment: .leading, spacing: 0) {
      PickerHeader(onBackClick: onBackClick)

      Text(
        L10n.string(
          state.contactsOnly ? .groupMembersPickerContactsOnly : .groupMembersPickerSubtitle)
      )
      .nyxTextStyle(NyxTypography.bodyMedium)
      .foregroundStyle(theme.colorScheme.onBackground.copy(alpha: 0.6))
      .padding(.horizontal, NyxDimensions.contentPaddingHorizontal)
      .padding(.vertical, NyxDimensions.spacingSmall)

      MemberSearchField(query: state.searchQuery, onQueryChange: onSearchQueryChange)

      Group {
        switch GroupMembersRenderPath(state) {
        case .loading: LoadingState()
        case .loadFailed: LoadFailedState(onRetryClick: onRetryClick)
        case .empty: EmptyState()
        case .noMatches: NoMatchesState(query: state.searchQuery)
        case .list: CandidateList(state: state, onCandidateToggle: onCandidateToggle)
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
    .floatingBottomAction {
      InviteFooter(state: state, onInviteClick: onInviteClick, onSkipClick: onSkipClick)
    }
    .background(theme.colorScheme.background.color.ignoresSafeArea())
  }
}

/// Back button plus the screen title.
private struct PickerHeader: View {
  let onBackClick: () -> Void

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    HStack(spacing: NyxDimensions.spacingSmall) {
      NyxIconButton(size: NyxDimensions.minTouchTarget, action: onBackClick) {
        NyxIconView(icon: .chevronLeft, label: L10n.string(.contentDescBack))
          .foregroundStyle(theme.colorScheme.onBackground)
      }

      Text(L10n.string(.groupMembersPickerTitle))
        .nyxTextStyle(NyxTypography.titleLarge)
        .foregroundStyle(theme.colorScheme.onBackground)
        .accessibilityAddTraits(.isHeader)

      Spacer(minLength: 0)
    }
    .padding(NyxDimensions.spacingSmall)
  }
}

/// Search input for narrowing the candidate list.
private struct MemberSearchField: View {
  let query: String
  let onQueryChange: @MainActor (String) -> Void

  @FocusState private var isFocused: Bool

  var body: some View {
    GlassTextField(
      placeholder: L10n.string(.groupMembersPickerSearchPlaceholder),
      text: Binding(get: { query }, set: { onQueryChange($0) }),
      showsSearchIcon: true,
      submitLabel: .search,
      focus: $isFocused
    )
    .padding(.horizontal, NyxDimensions.contentPaddingHorizontal)
    .padding(.vertical, NyxDimensions.spacingSmall)
  }
}

private struct CandidateList: View {
  let state: GroupMembersUiState
  let onCandidateToggle: (String) -> Void

  var body: some View {
    ScrollView {
      LazyVStack(spacing: NyxDimensions.spacingXSmall) {
        ForEach(state.visibleCandidates, id: \.pairwiseDid) { candidate in
          SelectableMemberRow(
            name: candidate.displayName,
            seed: candidate.conversationId,
            isSelected: state.isSelected(candidate.pairwiseDid),
            onToggle: { onCandidateToggle(candidate.pairwiseDid) },
            picture: candidate.picture,
            inviteFailed: state.inviteFailed(candidate.pairwiseDid),
            alreadyInvited: state.isAlreadyInvited(candidate.pairwiseDid),
            alreadyInGroup: state.isAlreadyInGroup(candidate.pairwiseDid),
            removedByCreator: state.isRemovedByCreator(candidate.pairwiseDid))
        }
      }
      .padding(.vertical, NyxDimensions.spacingSmall)
    }
    .scrollDismissesKeyboard(.interactively)
  }
}

private struct LoadingState: View {
  @Environment(\.nyxTheme) private var theme

  var body: some View {
    ProgressView()
      .tint(theme.colorScheme.onBackground.copy(alpha: 0.7).color)
  }
}

private struct LoadFailedState: View {
  let onRetryClick: () -> Void

  var body: some View {
    ErrorState(
      title: L10n.string(.errorStateChatsTitle),
      message: L10n.string(.errorStateBodyDevice),
      onRetry: onRetryClick)
  }
}

private struct EmptyState: View {
  @Environment(\.nyxTheme) private var theme

  var body: some View {
    VStack(spacing: NyxDimensions.spacingMedium) {
      Text(L10n.string(.groupMembersPickerEmptyTitle))
        .nyxTextStyle(NyxTypography.titleLarge)
        .foregroundStyle(theme.colorScheme.onBackground)
      Text(L10n.string(.groupMembersPickerEmptySubtitle))
        .nyxTextStyle(NyxTypography.bodyLarge)
        .foregroundStyle(theme.colorScheme.onBackground.copy(alpha: 0.75))
    }
    .multilineTextAlignment(.center)
    .padding(NyxDimensions.paddingXLarge)
  }
}

private struct NoMatchesState: View {
  let query: String

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    Text(L10n.string(.groupMembersPickerNoMatches, query))
      .nyxTextStyle(NyxTypography.bodyLarge)
      .foregroundStyle(theme.colorScheme.onBackground.copy(alpha: 0.7))
      .multilineTextAlignment(.center)
      .padding(NyxDimensions.paddingXLarge)
      .frame(maxHeight: .infinity, alignment: .top)
  }
}

/// Failure summary plus the Skip and Invite actions.
private struct InviteFooter: View {
  @Environment(\.nyxTheme) private var theme
  let state: GroupMembersUiState
  let onInviteClick: () -> Void
  let onSkipClick: () -> Void

  var body: some View {
    VStack(alignment: .leading, spacing: NyxDimensions.spacingSmall) {
      if let message = GroupMembersFooterText.failureMessage(state) {
        Text(message)
          .nyxTextStyle(NyxTypography.bodySmall)
          .foregroundStyle(theme.colors.errorText)
          .frame(maxWidth: .infinity, alignment: .leading)
      }

      ModalButtons(
        primary: GroupMembersFooterText.inviteLabel(state), enabled: state.canInvite,
        onPrimary: onInviteClick, cancel: L10n.string(.groupMembersPickerSkip),
        cancelEnabled: !state.isInviting, onCancel: onSkipClick)
    }
  }
}

#Preview("GroupMembersContent") {
  var state = GroupMembersUiState(groupId: "group-1", selectedDids: ["did:peer:alice"])
  state.isLoading = false
  state.candidates = [
    MemberCandidate(
      conversationId: "c1", pairwiseDid: "did:peer:alice", displayName: "Alice", ownName: "Alice"),
    MemberCandidate(
      conversationId: "c2", pairwiseDid: "did:peer:bob", displayName: "Bob", ownName: "Bob"),
  ]
  state.invitedDids = ["did:peer:bob"]
  return GroupMembersContent(
    state: state, onBackClick: {}, onSearchQueryChange: { _ in }, onCandidateToggle: { _ in },
    onInviteClick: {}, onSkipClick: {}, onRetryClick: {}
  )
  .nyxTheme()
}
