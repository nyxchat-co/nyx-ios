import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI

/// The Whistles tab.
///
/// The composition root drops it into the tab bar as Android's `MainScreen` does, with
/// `bottomContentPadding`, the height of the translucent bar the list scrolls behind, and
/// `onModalStateChanged`, told whether a sheet or a dialog of the selection is on screen so the
/// root can blur what lies outside the tab. A whistle's row calls `onOpenChat` with the
/// conversation's id, unless the list is selecting, where it toggles the row, and the empty state's call to action calls `onOpenDirectory`:
/// Android's `navigate(chatRoute(id))` and `navigate(ORG_DIRECTORY)`. The "+" button opens the sheet
/// of the Chats tab, whose rows call `onNewContact`, `onCreateGroup` and `onOpenDirectory`.
///
/// The screen keeps the first view model it is given and starts it as it first appears
/// (`WhistlesViewModel.onAppear()`, Android's `init`).
public struct WhistlesScreen: View {
  @State private var viewModel: WhistlesViewModel
  private let bottomContentPadding: CGFloat
  private let onModalStateChanged: ((Bool) -> Void)?
  private let onOpenChat: (String) -> Void
  private let onOpenDirectory: () -> Void
  private let onNewContact: () -> Void
  private let onCreateGroup: () -> Void
  private let onOpenArchivedWhistles: () -> Void

  public init(
    viewModel: WhistlesViewModel,
    bottomContentPadding: CGFloat = NyxDimensions.bottomNavHeight,
    onModalStateChanged: ((Bool) -> Void)? = nil,
    onOpenChat: @escaping (String) -> Void,
    onOpenDirectory: @escaping () -> Void,
    onNewContact: @escaping () -> Void,
    onCreateGroup: @escaping () -> Void,
    onOpenArchivedWhistles: @escaping () -> Void = {}
  ) {
    _viewModel = State(initialValue: viewModel)
    self.bottomContentPadding = bottomContentPadding
    self.onModalStateChanged = onModalStateChanged
    self.onOpenChat = onOpenChat
    self.onOpenDirectory = onOpenDirectory
    self.onNewContact = onNewContact
    self.onCreateGroup = onCreateGroup
    self.onOpenArchivedWhistles = onOpenArchivedWhistles
  }

  public var body: some View {
    WhistlesContent(
      state: viewModel.state,
      selection: viewModel.selection.state,
      bottomContentPadding: bottomContentPadding,
      actions: WhistlesActions(viewModel: viewModel)
    )
    .conversationSelectionDialogs(viewModel.selection)
    .onAppear { viewModel.onAppear() }
    .onChange(
      of: viewModel.state.isAnyModalVisible || viewModel.selection.state.hasDialog, initial: true
    ) { _, isAnyModalVisible in
      onModalStateChanged?(isAnyModalVisible)
    }
    .task {
      for await event in viewModel.events {
        switch event {
        case .navigateToChat(let conversationId): onOpenChat(conversationId)
        case .newConversation(let route):
          route.open(
            onNewContact: onNewContact, onCreateGroup: onCreateGroup,
            onOpenDirectory: onOpenDirectory, onOpenChat: onOpenChat)
        case .openArchivedWhistles: onOpenArchivedWhistles()
        }
      }
    }
  }
}

/// What the Whistles tab's controls call: the view model's handlers, or nothing in a preview.
@MainActor
struct WhistlesActions {
  var onSearchActivated: () -> Void = {}
  var onSearchDeactivated: () -> Void = {}
  var onSearchQueryChange: (String) -> Void = { _ in }
  var onWhistleClick: (String) -> Void = { _ in }
  var onWhistleLongPress: (Conversation) -> Void = { _ in }
  var onRetryLoadWhistles: () -> Void = {}
  var onArchivedRowClicked: () -> Void = {}
  var onNewWhistleSelected: () -> Void = {}
  var onStartNewChat: () -> Void = {}
  var onNewChatChooserDismissed: () -> Void = {}
  var onNewDirectChatSelected: () -> Void = {}
  var onNewGroupSelected: () -> Void = {}
  var onNewNoteToSelfSelected: () -> Void = {}
  var onSelectAll: () -> Void = {}
  var onSelectionExit: () -> Void = {}
  var onSelectionAction: (ConversationAction) -> Void = { _ in }

  init() {}

  init(viewModel: WhistlesViewModel) {
    onSearchActivated = viewModel.onSearchActivated
    onSearchDeactivated = viewModel.onSearchDeactivated
    onSearchQueryChange = viewModel.onSearchQueryChanged
    onWhistleClick = viewModel.onWhistleClicked
    onWhistleLongPress = viewModel.onWhistleLongPressed
    onRetryLoadWhistles = viewModel.onRetryLoadWhistles
    onArchivedRowClicked = viewModel.onArchivedRowClicked
    onNewWhistleSelected = viewModel.onNewWhistleSelected
    onStartNewChat = viewModel.onStartNewChat
    onNewChatChooserDismissed = viewModel.onNewChatChooserDismissed
    onNewDirectChatSelected = viewModel.onNewDirectChatSelected
    onNewGroupSelected = viewModel.onNewGroupSelected
    onNewNoteToSelfSelected = viewModel.onNewNoteToSelfSelected
    onSelectAll = viewModel.onSelectAllClicked
    onSelectionExit = viewModel.selection.exit
    onSelectionAction = viewModel.selection.onAction
  }
}

/// Which body the tab draws under its header, in the order Android's `when` tries them.
enum WhistlesRenderPath: Hashable {
  /// The search found nothing.
  case searchEmpty
  /// The list could not be read, and none is held.
  case loadFailed
  /// No whistles yet, and the one thing to do about it.
  case empty
  /// The list, or its spinner while it loads under an open search.
  case list
  /// The spinner of the first load.
  case loading

  init(_ state: WhistlesUiState) {
    if state.showSearchEmptyState {
      self = .searchEmpty
    } else if state.showLoadFailedState {
      self = .loadFailed
    } else if state.shouldShowEmptyState {
      self = .empty
    } else if state.shouldShowWhistles || state.isSearchActive {
      self = .list
    } else if state.isLoadingWhistles {
      self = .loading
    } else {
      self = .empty
    }
  }
}

/// `WhistlesScreen` drawn from a state, so a preview can show any: the header, the body, the new
/// whistle button, and the selection's bars over them.
struct WhistlesContent: View {
  let state: WhistlesUiState
  /// The selection of the list: its checkmarks, count and action bar.
  var selection = ConversationSelectionState()
  let bottomContentPadding: CGFloat
  let actions: WhistlesActions

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    ZStack {
      ZStack(alignment: .bottomTrailing) {
        VStack(spacing: 0) {
          if selection.isSelecting {
            SelectionTopBar(
              count: selection.count,
              onExit: actions.onSelectionExit,
              onSelectAll: actions.onSelectAll
            )
          } else if state.isSearchActive {
            SearchHeader(
              query: state.searchQuery,
              onQueryChange: actions.onSearchQueryChange,
              onBack: actions.onSearchDeactivated,
              placeholder: L10n.string(.searchWhistles)
            )
          } else {
            WhistlesHeader(
              isCompactMode: state.shouldShowCompactHeader,
              onSearchClick: actions.onSearchActivated
            )
          }

          content
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        }

        // The actions of the selection, above the translucent bar
        if selection.isSelecting {
          ConversationActionBar(actions: selection.actions, onAction: actions.onSelectionAction)
            .padding(.bottom, bottomContentPadding)
        } else {
          newWhistleButton
        }
      }
      .frame(maxWidth: .infinity, maxHeight: .infinity)
      .background(theme.colorScheme.background.color.ignoresSafeArea())
      // Android hands each modal its Haze state, which blurs the tab behind them.
      .modalBlur(state.isAnyModalVisible || selection.hasDialog)

      if state.showNewChatChooser {
        NewChatChooserSheet(
          onDismiss: actions.onNewChatChooserDismissed,
          onNewChatClick: actions.onNewDirectChatSelected,
          onNewGroupClick: actions.onNewGroupSelected,
          onNewWhistleClick: actions.onNewWhistleSelected,
          onNoteToSelfClick: actions.onNewNoteToSelfSelected
        )
      }
    }
  }

  @ViewBuilder
  private var content: some View {
    switch WhistlesRenderPath(state) {
    case .searchEmpty:
      SearchEmptyState(query: state.searchQuery)
    case .loadFailed:
      WhistlesLoadFailedState(onRetry: actions.onRetryLoadWhistles)
    case .empty:
      WhistlesEmptyState(onBrowseClick: actions.onNewWhistleSelected)
    case .list:
      WhistlesList(
        whistles: state.filteredWhistles,
        archivedCount: state.showArchivedRow && !selection.isSelecting ? state.archivedCount : 0,
        isLoading: state.isLoadingWhistles,
        searchQuery: state.searchQuery,
        selectedIds: selection.selectedIds,
        bottomContentPadding: bottomContentPadding,
        onWhistleClick: actions.onWhistleClick,
        onWhistleLongPress: actions.onWhistleLongPress,
        onArchivedRowClick: actions.onArchivedRowClicked
      )
    case .loading:
      WhistleSpinner(alpha: WhistleDefaults.progressAlpha)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
  }

  /// The round "+" button over the bottom bar: Android's FAB, `new_message` on the white pill. On
  /// iOS it opens the sheet of the Chats tab, one of whose rows starts a whistle.
  private var newWhistleButton: some View {
    GlassButton(
      "",
      size: .large,
      icon: .messageCirclePlus,
      iconSize: 32,
      isRound: true,
      contentDescription: L10n.string(.contentDescNewConversation),
      action: actions.onStartNewChat
    )
    .accessibilityIdentifier(NyxTestTags.newWhistleFab)
    .padding(.trailing, NyxDimensions.contentPaddingHorizontal)
    .padding(.bottom, bottomContentPadding + NyxDimensions.bottomBarFabSpacing)
  }
}

/// The tab's title and its search button: Android's `HeaderSection`. The title shrinks from 36 to
/// 24 points once there is a list under it.
struct WhistlesHeader: View {
  let isCompactMode: Bool
  let onSearchClick: () -> Void

  @Environment(\.nyxTheme) private var theme

  /// The title: Bricolage Grotesque at 36 points, or 24 compact, tracked -1.8 or -1.2, in the
  /// line of `bodyLarge`, the text style Compose's `Text` falls back to.
  static func titleStyle(isCompactMode: Bool) -> NyxTextStyle {
    NyxTypography.ambient.merging(
      fontFamily: .bricolageGrotesque,
      fontWeight: .normal,
      fontSize: isCompactMode ? 24 : 36,
      letterSpacing: isCompactMode ? -1.2 : -1.8
    )
  }

  static func verticalPadding(isCompactMode: Bool) -> CGFloat {
    isCompactMode
      ? NyxDimensions.tabHeaderVerticalPaddingCompact : NyxDimensions.tabHeaderVerticalPadding
  }

  var body: some View {
    HStack {
      Text(L10n.string(.whistlesTitle))
        .nyxTextStyleInLineBox(Self.titleStyle(isCompactMode: isCompactMode))
        .foregroundStyle(theme.colorScheme.onBackground)
        .accessibilityAddTraits(.isHeader)

      Spacer(minLength: 0)

      // Always there, as on Chats: the header looks the same with or without whistles.
      NyxIconButton(action: onSearchClick) {
        NyxIconView(
          icon: .search,
          size: NyxDimensions.iconSizeMedium,
          label: L10n.string(.searchWhistles)
        )
        .foregroundStyle(theme.colorScheme.onBackground)
      }
    }
    .padding(.horizontal, NyxDimensions.contentPaddingHorizontal)
    .padding(.vertical, Self.verticalPadding(isCompactMode: isCompactMode))
  }
}

/// The whistles, or a spinner while they load.
struct WhistlesList: View {
  let whistles: [Conversation]
  /// How many whistles the archive holds, 0 to leave its row out.
  let archivedCount: Int
  let isLoading: Bool
  let searchQuery: String
  let selectedIds: Set<String>
  let bottomContentPadding: CGFloat
  let onWhistleClick: (String) -> Void
  let onWhistleLongPress: (Conversation) -> Void
  let onArchivedRowClick: () -> Void

  var body: some View {
    if isLoading {
      WhistleSpinner(alpha: WhistleDefaults.progressAlpha)
        .padding(NyxDimensions.emptyStatePadding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
    } else {
      ScrollView(.vertical) {
        LazyVStack(spacing: 0) {
          ForEach(whistles, id: \.id) { whistle in
            ChatItem(
              WhistleRow.model(whistle),
              searchQuery: searchQuery,
              isSelected: selectedIds.contains(whistle.id),
              onTap: { onWhistleClick(whistle.id) },
              onLongPress: { onWhistleLongPress(whistle) }
            )
          }
          if archivedCount > 0 {
            ArchivedChatsRow(count: archivedCount, onClick: onArchivedRowClick)
          }
        }
        .padding(.top, NyxDimensions.tabListTopPadding)
        // Clears the translucent bar the list scrolls behind.
        .padding(.bottom, bottomContentPadding + NyxDimensions.bottomBarContentSpacing)
      }
    }
  }
}

/// Nothing to show yet, plus the one thing there is to do about it: Android's
/// `EmptyStateSection`.
///
/// The call to action lands on the organisation directory — the same destination as the new
/// whistle button, which is a round glyph a first-time user has no reason to read as "start
/// here".
struct WhistlesEmptyState: View {
  let onBrowseClick: () -> Void

  @Environment(\.nyxTheme) private var theme

  /// The title: Bricolage Grotesque at 24 points tracked -1.2, in the line of `bodyLarge`.
  static let titleStyle = NyxTypography.ambient.merging(
    fontFamily: .bricolageGrotesque, fontWeight: .normal, fontSize: .ui(24),
    letterSpacing: .ui(-1.2))

  /// The subtitle: Inter at 16 points, in the line of `bodyLarge`.
  static let subtitleStyle = NyxTypography.ambient.merging(
    fontFamily: .inter, fontWeight: .normal, fontSize: .ui(16))

  var body: some View {
    VStack(spacing: NyxDimensions.emptyStateSpacing) {
      NyxIconView(icon: .messagesOff, size: .ui(40), label: L10n.string(.contentDescNoWhistles))
        .foregroundStyle(theme.colorScheme.onBackground)

      Text(L10n.string(.whistlesEmptyTitle))
        .nyxTextStyleInLineBox(Self.titleStyle)
        .foregroundStyle(theme.colorScheme.onBackground)
        .multilineTextAlignment(.center)

      Text(L10n.string(.whistlesEmptySubtitle))
        .nyxTextStyleInLineBox(Self.subtitleStyle)
        .foregroundStyle(
          theme.colorScheme.onBackground.copy(alpha: WhistleDefaults.secondaryAlpha)
        )
        .multilineTextAlignment(.center)

      GlassButton(
        L10n.string(.whistlesDirectoryBrowse),
        size: .small,
        icon: nil,
        action: onBrowseClick
      )
    }
    .padding(NyxDimensions.emptyStatePadding)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
  }
}

/// A read of the list that failed, with a retry, where the list would be. Not the empty state: an
/// error says the answer is unknown, and "no whistles" would claim there are none.
struct WhistlesLoadFailedState: View {
  let onRetry: () -> Void

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    VStack(spacing: NyxDimensions.emptyStateSpacing) {
      Text(L10n.string(.whistlesLoadFailedTitle))
        .nyxTextStyleInLineBox(WhistlesEmptyState.subtitleStyle)
        .foregroundStyle(
          theme.colorScheme.onBackground.copy(alpha: WhistleDefaults.secondaryAlpha)
        )
        .multilineTextAlignment(.center)
      Button(L10n.string(.errorActionRetry), action: onRetry)
        .foregroundStyle(theme.colorScheme.onBackground)
    }
    .padding(NyxDimensions.emptyStatePadding)
    .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
  }
}

private enum WhistlesPreview {
  static func whistle(
    id: String, name: String, text: String, status: ConversationStatus, unread: Int = 0
  ) -> Conversation {
    Conversation(
      id: id,
      name: name,
      participants: [],
      lastMessage: Message(
        id: "\(id)-last", conversationId: id, senderId: "org", content: text,
        timestamp: 1_788_000_000_000, status: .delivered, type: .text),
      unreadCount: unread,
      isPinned: false,
      createdAt: 1_788_000_000_000,
      updatedAt: 1_788_000_000_000,
      type: .whistle,
      status: status,
      avatarUrl: nil
    )
  }

  static let whistles = [
    whistle(
      id: "w1", name: "Demo News", text: "Thank you, we are looking into it.", status: .active,
      unread: 2),
    whistle(id: "w2", name: "Watchdog", text: "I have documents.", status: .pending),
    whistle(id: "w3", name: "Northern Labour Bureau", text: "Closed.", status: .closed),
  ]
}

#Preview("WhistlesScreen") {
  WhistlesContent(
    state: WhistlesUiState(filteredWhistles: WhistlesPreview.whistles),
    bottomContentPadding: NyxDimensions.bottomNavHeight,
    actions: WhistlesActions()
  )
  .nyxTheme()
}

#Preview("WhistlesScreen, empty") {
  WhistlesContent(
    state: WhistlesUiState(), bottomContentPadding: NyxDimensions.bottomNavHeight,
    actions: WhistlesActions()
  )
  .nyxTheme()
}

#Preview("WhistlesScreen, loading") {
  WhistlesContent(
    state: WhistlesUiState(isLoadingWhistles: true),
    bottomContentPadding: NyxDimensions.bottomNavHeight, actions: WhistlesActions()
  )
  .nyxTheme()
}

#Preview("WhistlesScreen, selecting") {
  WhistlesContent(
    state: WhistlesUiState(filteredWhistles: WhistlesPreview.whistles),
    selection: {
      var selection = ConversationSelectionState()
      selection.selectedIds = [WhistlesPreview.whistles[0].id]
      selection.actions = ConversationActions.available(
        selection: [WhistlesPreview.whistles[0]], inHiddenList: false)
      return selection
    }(),
    bottomContentPadding: NyxDimensions.bottomNavHeight,
    actions: WhistlesActions()
  )
  .nyxTheme()
}
