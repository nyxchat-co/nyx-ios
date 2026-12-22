import NyxDesignSystem
import NyxDomain
import NyxFoundation
import NyxL10n
import Observation

/// What the Whistles tab shows.
public struct WhistlesUiState: Sendable, Hashable {
  /// The whistles the search leaves, or every whistle outside a search.
  public var filteredWhistles: [Conversation]
  /// How many whistles are archived, which the list's last row opens.
  public var archivedCount: Int
  /// The query the list was filtered with, or the one being typed until its pause is over.
  public var searchQuery: String
  public var isSearchActive: Bool
  public var isLoadingWhistles: Bool
  /// The last read of the list failed: with no whistle to show, the tab says so and offers a
  /// retry, not "no whistles".
  public var loadFailed: Bool
  /// The sheet offering "New chat", "New group" and "New whistle", which the "+" button opens.
  public var showNewChatChooser: Bool

  public init(
    filteredWhistles: [Conversation] = [],
    archivedCount: Int = 0,
    searchQuery: String = "",
    isSearchActive: Bool = false,
    isLoadingWhistles: Bool = false,
    loadFailed: Bool = false,
    showNewChatChooser: Bool = false
  ) {
    self.filteredWhistles = filteredWhistles
    self.archivedCount = archivedCount
    self.searchQuery = searchQuery
    self.isSearchActive = isSearchActive
    self.isLoadingWhistles = isLoadingWhistles
    self.loadFailed = loadFailed
    self.showNewChatChooser = showNewChatChooser
  }

  public var hasSearchQuery: Bool { !KotlinText.isBlank(searchQuery) }

  public var showSearchEmptyState: Bool {
    isSearchActive && hasSearchQuery && filteredWhistles.isEmpty
  }

  public var shouldShowCompactHeader: Bool {
    !filteredWhistles.isEmpty && !isLoadingWhistles && !isSearchActive
  }

  public var shouldShowEmptyState: Bool {
    !isSearchActive && filteredWhistles.isEmpty && archivedCount == 0 && !isLoadingWhistles
      && !loadFailed
  }

  public var showLoadFailedState: Bool {
    !isSearchActive && filteredWhistles.isEmpty && archivedCount == 0 && !isLoadingWhistles
      && loadFailed
  }

  public var shouldShowWhistles: Bool {
    (!filteredWhistles.isEmpty || archivedCount > 0) && !isLoadingWhistles
  }

  /// Whether the "Archived" row shows under the list.
  public var showArchivedRow: Bool { archivedCount > 0 && !isSearchActive }

  /// Whether the new chat chooser is on screen. The screen adds the selection's dialogs, and tells
  /// its owner so it can blur what lies outside.
  public var isAnyModalVisible: Bool { showNewChatChooser }

}

/// Where the Whistles tab sends the user, for the composition root to carry out: the
/// `navigationHandler.navigate` calls of Android's view model.
public enum WhistlesEvent: Sendable, Hashable {
  /// Opens the whistle's conversation: `Destinations.chatRoute(conversationId)`.
  case navigateToChat(conversationId: String)
  /// A choice of the new-conversation sheet, the same sheet as the Chats tab's, or the empty
  /// state's call to action, which is its "New whistle".
  case newConversation(NewConversationRoute)
  /// Opens the archived whistles.
  case openArchivedWhistles
}

/// The Whistles tab's logic: the conversations with organisations.
///
/// It loads whistles only; the header is the fixed tab title, which keeps any display name out of
/// a whistle screen (`docs/protocols/whistles.md`, "Handshake messages"). Its dependencies are the
/// conversation list use case, the note to self's use case (for the sheet's last row) and the
/// list's multi-select (`selection`): nothing here reads the user's profile. A long press on a row
/// enters selection mode, a tap toggles, and Close whistle, Hide, Delete and the rest act on the
/// selection together.
///
/// The list is Android's `combine` of the whistles, the search query after a 300 ms pause and
/// whether the search is open: it is rebuilt whenever one of them changes, and not before the
/// paused query first comes out. An empty query comes out at once, so the first list is not held
/// back by the pause. Each rebuild publishes the query the list was built from next to it, and
/// whether the whistles have been loaded yet: the screen shows loading, never the empty state,
/// until the first load answers.
///
/// What a handler changes before its job's first suspension it changes inside the call, as
/// Android's `Dispatchers.Main.immediate` runs a job up to there at once. The tab starts loading
/// as it first appears (`onAppear()`, Android's `init`).
@MainActor
@Observable
public final class WhistlesViewModel: BaseViewModel {
  /// `SEARCH_DEBOUNCE_DELAY`: the pause after the last keystroke before the list follows.
  static let searchDebounceDelay = Duration.milliseconds(300)

  public private(set) var state = WhistlesUiState(isLoadingWhistles: true)

  private let getConversationsUseCase:
    any NoParamsUseCase<AsyncThrowingStream<[Conversation], any Error>>
  private let eventSource: ViewModelEvents<WhistlesEvent>
  private let newConversationRoutes: NewConversationRoutes

  /// The multi-select of the list. Its state is its own, so the list's state carries nothing of it.
  public let selection: ConversationSelection

  /// The search query and its pause: Android's `searchQuery` flow and its debounce.
  @ObservationIgnored private let searchQuery: SearchQueryDebounce
  /// Android's `isSearchActive` flow.
  @ObservationIgnored private var isSearchActive = false
  /// Android's `allWhistles` flow: every whistle the last load listed, nil until the first load
  /// answers, so "loading" and "no whistles" are never confused.
  @ObservationIgnored private var allWhistles: [Conversation]?
  /// Whether the tab has appeared, so loading has started.
  @ObservationIgnored private var hasAppeared = false
  @ObservationIgnored private var loadJob: Task<Void, Never>?

  /// `clock` times the search pause.
  public init(
    getConversationsUseCase: any NoParamsUseCase<AsyncThrowingStream<[Conversation], any Error>>,
    openNoteToSelfUseCase: OpenNoteToSelfUseCase,
    selection: ConversationSelection,
    globalErrorHandler: (any ErrorHandler)? = nil,
    clock: any Clock<Duration> = ContinuousClock()
  ) {
    self.getConversationsUseCase = getConversationsUseCase
    let eventSource = ViewModelEvents<WhistlesEvent>()
    self.eventSource = eventSource
    newConversationRoutes = NewConversationRoutes(openNoteToSelfUseCase: openNoteToSelfUseCase) {
      eventSource.send(.newConversation($0))
    }
    self.selection = selection
    // An empty query passes at once: a fixed pause held back the first list for 300 ms after
    // loading ended, and the empty state flashed in between
    searchQuery = SearchQueryDebounce(clock: clock) {
      $0.isEmpty ? .zero : Self.searchDebounceDelay
    }
    super.init(logCategory: .whistles, globalErrorHandler: globalErrorHandler)
  }

  /// The tab's one-shot instructions. Each read subscribes anew; an event sent with no subscriber
  /// is dropped.
  public var events: AsyncStream<WhistlesEvent> { eventSource.stream }

  /// The tab has appeared: loads the whistles and starts the search pipeline the first time, as
  /// Android's `init` does, and does nothing on later calls.
  public func onAppear() {
    guard !hasAppeared else { return }
    hasAppeared = true
    loadWhistles()
    setupFiltering()
  }

  // MARK: Loading and filtering

  private func setupFiltering() {
    searchQuery.start(
      launch: { [weak self] block in self?.launchWithErrorHandling(block) },
      onQuery: { [weak self] _ in self?.applyFilter() }
    )
  }

  /// Android's `combine` block and its collector: the list `allWhistles` holds, narrowed by the
  /// paused query while the search is open, published with the query and the search state it was
  /// built from, and with the end of loading, never before the list it belongs to. Nothing is
  /// published before the paused query first comes out.
  private func applyFilter() {
    guard let query = searchQuery.debouncedQuery else { return }
    let whistles = allWhistles ?? []
    let matches = SearchText.matcher(for: query)
    let filtered =
      if isSearchActive && !KotlinText.isBlank(query) {
        whistles.filter { conversation in
          matches(conversation.displayName)
            || conversation.lastMessage.map { matches($0.content) } == true
        }
      } else {
        whistles.filter { !$0.isArchived }
      }
    state.filteredWhistles = filtered
    state.isLoadingWhistles = allWhistles == nil
    state.searchQuery = query
    state.isSearchActive = isSearchActive
  }

  /// Android's `allWhistles.value =`: an equal list changes nothing, as a state flow drops it.
  private func setAllWhistles(_ whistles: [Conversation]) {
    guard whistles != allWhistles else { return }
    allWhistles = whistles
    applyFilter()
  }

  /// Android's `isSearchActive.value =`.
  private func setSearchActive(_ active: Bool) {
    guard active != isSearchActive else { return }
    isSearchActive = active
    applyFilter()
  }

  /// Collects the conversations and keeps the whistles. A stream that fails keeps the list the tab
  /// shows, ends the spinner on an empty one when none came, and raises a banner whose Retry
  /// follows the stream again. A call replaces the collector the one before started.
  private func loadWhistles() {
    loadJob?.cancel()
    loadJob = launchWithErrorHandling { [self] in
      do {
        let conversations = try await getConversationsUseCase()
        for try await list in conversations {
          // WHISTLE conversations only.
          let whistles = list.filter { $0.type == .whistle }
          state.loadFailed = false
          state.archivedCount = whistles.filter(\.isArchived).count
          setAllWhistles(whistles)
          selection.onRowsChanged(whistles)
        }
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        log.warning("Failed to load whistles: \(errorTypeName(error))")
        setAllWhistles(allWhistles ?? [])
        state.loadFailed = true
        showBanner(
          .actionFailed(
            message: "Whistle list failed", messageKey: L10nKey.errorWhistlesLoadFailed.rawValue,
            cause: error),
          retry: { [weak self] in self?.onRetryLoadWhistles() })
      }
    }
  }

  // MARK: Search

  public func onSearchActivated() {
    setSearchActive(true)
    state.isSearchActive = true
  }

  public func onSearchDeactivated() {
    setSearchActive(false)
    searchQuery.set("")
    state.isSearchActive = false
    state.searchQuery = ""
  }

  public func onSearchQueryChanged(_ query: String) {
    searchQuery.set(query)
    state.searchQuery = query
  }

  // MARK: Rows and the selection

  /// Opens the whistle's chat, or toggles the row while the list is selecting.
  public func onWhistleClicked(_ conversationId: String) {
    if let conversation = allWhistles?.first(where: { $0.id == conversationId }),
      selection.onRowTap(conversation)
    {
      return
    }
    eventSource.send(.navigateToChat(conversationId: conversationId))
  }

  /// A long press enters selection mode with the row selected, or toggles it when already in it.
  public func onWhistleLongPressed(_ conversation: Conversation) {
    selection.onLongPress(conversation)
  }

  /// "Select all" in the selection bar.
  public func onSelectAllClicked() {
    selection.selectAll(state.filteredWhistles)
  }

  // MARK: Navigation

  /// A whistle starts by choosing an organisation from the signed directory, not by adding a
  /// contact: the source never scans a code and never exchanges an out-of-band nonce with a
  /// human. The empty state's call to action and the sheet's "New whistle" land here.
  public func onNewWhistleSelected() {
    state.showNewChatChooser = false
    newConversationRoutes.newWhistle()
  }

  /// The "+" button was tapped: the same sheet as the Chats tab's, with its four starts.
  public func onStartNewChat() {
    state.showNewChatChooser = true
  }

  public func onNewChatChooserDismissed() {
    state.showNewChatChooser = false
  }

  /// "New chat": the new-contact flow.
  public func onNewDirectChatSelected() {
    state.showNewChatChooser = false
    newConversationRoutes.newContact()
  }

  /// "New group": the app-wide create-group modal.
  public func onNewGroupSelected() {
    state.showNewChatChooser = false
    newConversationRoutes.newGroup()
  }

  /// "Note to self": opens it, creating its conversation the first time. A hidden note opens only
  /// for the secret code.
  public func onNewNoteToSelfSelected() {
    state.showNewChatChooser = false
    launchWithErrorHandling { [self] in
      try await newConversationRoutes.openNoteToSelf(askCode: selection.askCode)
    }
  }

  /// The "Archived" row was tapped.
  public func onArchivedRowClicked() {
    eventSource.send(.openArchivedWhistles)
  }

  /// Loads the whistles again; the new collector replaces the first.
  public func onRefresh() {
    loadWhistles()
  }

  /// The retry of the load-failed state and of its banner.
  public func onRetryLoadWhistles() {
    loadWhistles()
  }
}
