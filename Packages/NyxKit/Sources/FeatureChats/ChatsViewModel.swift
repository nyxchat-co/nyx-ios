import NyxDesignSystem
import NyxDomain
import NyxFoundation
import NyxL10n
import Observation

/// Drives the Chats tab.
///
/// It loads the user's profile, follows the conversations, the names of the members who left each
/// group, the groups whose creator removed us and the recent contacts, filters the conversations by
/// the chat filter or, while searching, by the search filter and the query, and searches the people
/// and the messages for the query. The query takes effect 300 ms after it last changed
/// (`SEARCH_DEBOUNCE_DELAY`), on `clock`. Opening a chat, starting a one-to-one chat and starting a
/// group are `events` for the composition root. The note to self is pinned above the list while
/// nothing narrows it, and the first tap on it creates its conversation.
///
/// A long press on a row enters selection mode (`selection`): a tap toggles, and the bulk actions
/// are the selection's own. A long press on a recent contact opens the sheet of their conversation
/// with the same actions, run through the same selection. The debounced query is also asked
/// whether it is the secret code, on its own job that the searches never see, so a wrong code
/// behaves like any other query; the right one adds the "Hidden chats" row, until the query is
/// edited.
///
/// Android follows each input with a `StateFlow` and recomputes in `combine` collectors; here each
/// handler that changes an input recomputes what reads it, once the debounced query has its first
/// value, as `combine` emits only once every input has one. The people and the message searches
/// restart when one of their inputs changes, the previous search cancelled; Android collects one
/// search to its end before it takes the next, which a search over a live database stream never
/// reaches (see parity.md, Platform differences, Chats search).
///
/// Android loads in the view model's `init`. Here it loads when the screen first appears
/// (`onAppear()`) and building the view model does nothing: SwiftUI runs a screen's initializer on
/// every evaluation of its parent and keeps only the first `@State` value. What a handler changes
/// before its job's first suspension it changes inside the call, before the job is launched, as
/// Android's `Dispatchers.Main.immediate` runs a job up to there at once.
@MainActor
@Observable
public final class ChatsViewModel: BaseViewModel {
  /// How long the query must stay unchanged before it takes effect: `SEARCH_DEBOUNCE_DELAY`.
  static let searchDebounceDelay = Duration.milliseconds(300)

  public private(set) var state = ChatsUiState()

  private let getUserProfileUseCase: any NoParamsUseCase<GetUserProfileUseCase.Result>
  private let getConversationsUseCase:
    any NoParamsUseCase<AsyncThrowingStream<[Conversation], any Error>>
  private let filterConversationsUseCase: FilterConversationsUseCase
  /// Taken as Android takes it, and not called, as on Android: the filter use case searches.
  private let searchConversationsUseCase: SearchConversationsUseCase
  private let getRecentContactsUseCase:
    any NoParamsUseCase<AsyncThrowingStream<[RecentContact], any Error>>
  private let searchPeopleUseCase:
    any UseCase<SearchPeopleUseCase.Params, AsyncThrowingStream<[RecentContact], any Error>>
  private let searchMessagesUseCase:
    any UseCase<SearchMessagesUseCase.Params, AsyncThrowingStream<[MessageSearchResult], any Error>>
  private let matchHiddenCodeUseCase: any UseCase<String, Bool>
  private let hiddenReveal: HiddenReveal
  private let getConversationForContactUseCase: any UseCase<String, Conversation?>
  private let getLeftGroupMemberNamesUseCase:
    any NoParamsUseCase<AsyncThrowingStream<[String: [String: String]], any Error>>
  private let observeMailboxChats: ObserveMailboxConversationsUseCase?
  private let observeMoveProgress: ObserveMailboxMigrationUseCase?
  private let observePrivacyLevel: ObservePrivacyLevelUseCase?
  private let owedHistory: (any HistoryWatching)?
  @ObservationIgnored private var atMaximum = false
  @ObservationIgnored private var moveProgress: MailboxMigrationProgress?
  private let getGroupsWeWereRemovedFromUseCase:
    any NoParamsUseCase<AsyncThrowingStream<Set<String>, any Error>>
  private let clock: any Clock<Duration>
  private let eventSource: ViewModelEvents<ChatsEvent>
  private let newConversationRoutes: NewConversationRoutes

  /// The multi-select of the list. Its state is its own, so the list's state carries nothing of it.
  public let selection: ConversationSelection

  // The inputs, Android's private `MutableStateFlow`s. The state shows each where Android copies
  // it into `uiState`.
  @ObservationIgnored private var currentFilter: ChatFilter = .all
  /// The rows the Unread filter showed since it was picked, which it keeps once they are read.
  @ObservationIgnored private var keptUnreadIds: Set<String> = []
  @ObservationIgnored private var searchQuery = ""
  @ObservationIgnored private var isSearchActive = false
  @ObservationIgnored private var allConversations: [Conversation] = []
  @ObservationIgnored private var searchFilter: SearchFilter = .people
  @ObservationIgnored private var recentContacts: [RecentContact] = []
  @ObservationIgnored private var searchResults: [RecentContact] = []
  @ObservationIgnored private var messageSearchResults: [MessageSearchResult] = []

  /// The query once it has stayed unchanged for `searchDebounceDelay`, nil until the first time.
  @ObservationIgnored private var debouncedSearchQuery: String?

  @ObservationIgnored private var debounceJob: Task<Void, Never>?
  @ObservationIgnored private var peopleSearchJob: Task<Void, Never>?
  @ObservationIgnored private var messageSearchJob: Task<Void, Never>?
  /// Whether the last search of each kind failed.
  @ObservationIgnored private var peopleSearchFailed = false
  @ObservationIgnored private var messageSearchFailed = false
  @ObservationIgnored private var hiddenCodeJob: Task<Void, Never>?
  /// The jobs that follow the repository streams, which `onRefresh()` starts again.
  @ObservationIgnored private var streamJobs: [Task<Void, Never>] = []

  /// Whether the screen has appeared, so the tab has started loading.
  @ObservationIgnored private var hasAppeared = false

  /// Whether a tapped contact's conversation is being looked up, so a second tap is ignored
  /// until the lookup ends. Android has no such guard; parity.md lists it.
  @ObservationIgnored private(set) var isOpeningContact = false

  /// `clock` times the query's debounce.
  public init(
    getUserProfileUseCase: any NoParamsUseCase<GetUserProfileUseCase.Result>,
    getConversationsUseCase: any NoParamsUseCase<AsyncThrowingStream<[Conversation], any Error>>,
    filterConversationsUseCase: FilterConversationsUseCase,
    searchConversationsUseCase: SearchConversationsUseCase,
    getRecentContactsUseCase: any NoParamsUseCase<
      AsyncThrowingStream<[RecentContact], any Error>
    >,
    searchPeopleUseCase: any UseCase<
      SearchPeopleUseCase.Params, AsyncThrowingStream<[RecentContact], any Error>
    >,
    searchMessagesUseCase: any UseCase<
      SearchMessagesUseCase.Params, AsyncThrowingStream<[MessageSearchResult], any Error>
    >,
    matchHiddenCodeUseCase: any UseCase<String, Bool>,
    openNoteToSelfUseCase: OpenNoteToSelfUseCase,
    hiddenReveal: HiddenReveal,
    selection: ConversationSelection,
    getConversationForContactUseCase: any UseCase<String, Conversation?>,
    getLeftGroupMemberNamesUseCase: any NoParamsUseCase<
      AsyncThrowingStream<[String: [String: String]], any Error>
    >,
    getGroupsWeWereRemovedFromUseCase: any NoParamsUseCase<
      AsyncThrowingStream<Set<String>, any Error>
    >,
    observeMailboxChats: ObserveMailboxConversationsUseCase? = nil,
    observeMoveProgress: ObserveMailboxMigrationUseCase? = nil,
    observePrivacyLevel: ObservePrivacyLevelUseCase? = nil,
    owedHistory: (any HistoryWatching)? = nil,
    clock: any Clock<Duration> = ContinuousClock(),
    globalErrorHandler: (any ErrorHandler)? = nil
  ) {
    self.observeMailboxChats = observeMailboxChats
    self.observeMoveProgress = observeMoveProgress
    self.observePrivacyLevel = observePrivacyLevel
    self.owedHistory = owedHistory
    self.getUserProfileUseCase = getUserProfileUseCase
    self.getConversationsUseCase = getConversationsUseCase
    self.filterConversationsUseCase = filterConversationsUseCase
    self.searchConversationsUseCase = searchConversationsUseCase
    self.getRecentContactsUseCase = getRecentContactsUseCase
    self.searchPeopleUseCase = searchPeopleUseCase
    self.searchMessagesUseCase = searchMessagesUseCase
    self.matchHiddenCodeUseCase = matchHiddenCodeUseCase
    let eventSource = ViewModelEvents<ChatsEvent>()
    self.eventSource = eventSource
    newConversationRoutes = NewConversationRoutes(openNoteToSelfUseCase: openNoteToSelfUseCase) {
      eventSource.send(.newConversation($0))
    }
    self.hiddenReveal = hiddenReveal
    self.selection = selection
    self.getConversationForContactUseCase = getConversationForContactUseCase
    self.getLeftGroupMemberNamesUseCase = getLeftGroupMemberNamesUseCase
    self.getGroupsWeWereRemovedFromUseCase = getGroupsWeWereRemovedFromUseCase
    self.clock = clock
    super.init(logCategory: .chat, globalErrorHandler: globalErrorHandler)
  }

  /// The screen's one-shot instructions. Each read subscribes anew; an event sent with no
  /// subscriber is dropped, as Android's navigation call goes nowhere with no screen.
  public var events: AsyncStream<ChatsEvent> { eventSource.stream }

  /// The screen has appeared: starts the tab the first time, as Android's `init` does, and does
  /// nothing on later calls.
  public func onAppear() {
    guard !hasAppeared else { return }
    hasAppeared = true
    loadData()
    // setupFiltering, setupSearchFiltering and setupMessageSearchFiltering: each waits for the
    // first debounced query.
    restartDebounce()
    loadRecentContacts()
  }

  // MARK: Loading

  private func loadData() {
    loadUserProfile()
    loadConversations()
    loadLeftGroupMemberNames()
    loadGroupsWeWereRemovedFrom()
    loadMailboxChats()
    loadMoveProgress()
    loadHistoryState()
  }

  private func loadUserProfile() {
    launchWithErrorHandling { [self] in
      do {
        switch try await getUserProfileUseCase() {
        case .success(let user):
          state.displayName = user.displayName
        case .noUser:
          state.displayName = ""
        }
        state.isLoadingUser = false
      } catch is CancellationError {
        // The screen went away: nothing failed. Android's catch-all takes the fallback here too.
        throw CancellationError()
      } catch {
        // Logged, with no banner, for an expected failure while the app starts up.
        log.warning("Failed to load user profile during initialization: \(errorTypeName(error))")
        state.displayName = ""
        state.isLoadingUser = false
      }
    }
  }

  private func loadConversations() {
    state.isLoadingConversations = true
    followStream { [self] in
      do {
        for try await conversations in try await getConversationsUseCase() {
          try Task.checkCancellation()
          // How many direct chats and groups there are decides whether the filters show.
          state.isLoadingConversations = false
          state.conversationsLoadFailed = false
          let chats = conversations.filter { !$0.isArchived }
          state.directMessageCount = chats.filter { $0.type == .direct }.count
          state.groupCount = chats.filter { $0.type == .group }.count
          state.archivedCount =
            conversations.filter {
              $0.isArchived && ($0.type == .direct || $0.type == .group)
            }.count
          state.hasUnreadChats = chats.contains {
            ($0.type == .direct || $0.type == .group) && $0.hasUnreadMessages
          }
          state.noteToSelfCount = conversations.filter { $0.type == .noteToSelf }.count
          allConversations = conversations
          refilter()
          selection.onRowsChanged(conversations)
        }
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        // The list stays as the stream last delivered it: a failed read is never "no chats"
        log.warning("Failed to load conversations: \(errorTypeName(error))")
        state.isLoadingConversations = false
        state.conversationsLoadFailed = true
        showBanner(
          .actionFailed(
            message: "Conversation list failed", messageKey: L10nKey.errorChatsLoadFailed.rawValue,
            cause: error),
          retry: { [weak self] in self?.onRetryLoadConversations() })
      }
    }
  }

  /// The retry of the list's load-failed state: the stream is followed again.
  public func onRetryLoadConversations() {
    loadConversations()
  }

  /// Follows the names of the members who left each group: they are no longer participants, and a
  /// group row's preview still names its last message's sender by them.
  private func loadLeftGroupMemberNames() {
    followStream { [self] in
      do {
        for try await names in try await getLeftGroupMemberNamesUseCase() {
          try Task.checkCancellation()
          state.leftGroupMemberNames = names
        }
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        log.warning("Left group member stream failed: \(errorTypeName(error))")
        state.leftGroupMemberNames = [:]
      }
    }
  }

  /// Follows the groups whose creator removed us (`docs/protocols/groups.md`, "Leaving and
  /// removal"): their row says "Removed" where a group we left says "Left".
  private func loadGroupsWeWereRemovedFrom() {
    followStream { [self] in
      do {
        for try await groupIds in try await getGroupsWeWereRemovedFromUseCase() {
          try Task.checkCancellation()
          state.removedGroupIds = groupIds
        }
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        log.warning("Removed group stream failed: \(errorTypeName(error))")
        state.removedGroupIds = []
      }
    }
  }

  /// Follows the chats that run on their own mailbox, which wear a mask.
  private func loadMailboxChats() {
    guard let observeMailboxChats else { return }
    followStream { [self] in
      for await ids in observeMailboxChats() {
        try Task.checkCancellation()
        state.mailboxChatIds = ids
      }
    }
  }

  /// Follows where the messages of a linked device are, for the strip above the list.
  private func loadHistoryState() {
    guard let owedHistory else { return }
    followStream { [self] in
      for await history in owedHistory.observeHistoryState() {
        try Task.checkCancellation()
        state.history = history
      }
    }
  }

  /// A tap on the strip: the messages are tried for now.
  public func onHistoryClicked() {
    owedHistory?.tryNow()
  }

  /// Follows the move of the chats between the main account and mailboxes, for the strip above the
  /// list: onto mailboxes at Maximum, back to the account below it.
  private func loadMoveProgress() {
    guard let observeMoveProgress, let observePrivacyLevel else { return }
    followStream { [self] in
      for await level in observePrivacyLevel() {
        try Task.checkCancellation()
        atMaximum = level.maxAnonymity
        state.moveProgress = Self.visibleMove(atMaximum: atMaximum, progress: moveProgress)
      }
    }
    followStream { [self] in
      for await progress in observeMoveProgress() {
        try Task.checkCancellation()
        moveProgress = progress
        state.moveProgress = Self.visibleMove(atMaximum: atMaximum, progress: progress)
      }
    }
  }

  /// The progress to show: the move onto mailboxes at Maximum and the move back below it, and only
  /// while a chat is left to move whose contact may still follow.
  static func visibleMove(
    atMaximum: Bool, progress: MailboxMigrationProgress?
  ) -> MailboxMigrationProgress? {
    progress?.shown(atMaximum: atMaximum)?.inStrip
  }

  /// A failure empties the contacts without copying them into the state, as on Android.
  private func loadRecentContacts() {
    followStream { [self] in
      do {
        for try await contacts in try await getRecentContactsUseCase() {
          try Task.checkCancellation()
          recentContacts = contacts
          updateUiState()
        }
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        log.warning("Failed to load recent contacts during initialization: \(errorTypeName(error))")
        recentContacts = []
      }
    }
  }

  /// Runs `body`, which follows a repository stream, as a job that `onRefresh()` replaces.
  private func followStream(_ body: @escaping @MainActor () async throws -> Void) {
    streamJobs.append(launchWithErrorHandling(body))
  }

  // MARK: Filtering and search

  /// `setupFiltering`'s collector: the conversations the filter keeps. While searching, the
  /// search filter picks the chat filter (people search keeps every conversation) and a query
  /// that is not blank narrows them.
  private func refilter() {
    guard let debouncedSearchQuery else { return }
    let effectiveFilter: ChatFilter =
      if isSearchActive {
        switch searchFilter {
        case .messages: .messages
        case .groups: .groups
        case .people: .all
        }
      } else {
        currentFilter
      }
    let effectiveSearchQuery =
      isSearchActive && !KotlinText.isBlank(debouncedSearchQuery) ? debouncedSearchQuery : nil

    state.filteredConversations = filterConversationsUseCase(
      conversations: allConversations, filter: effectiveFilter, searchQuery: effectiveSearchQuery,
      includeArchived: effectiveSearchQuery != nil, keeping: keptUnreadIds)
    if effectiveFilter == .unread { keptUnreadIds.formUnion(state.filteredConversations.map(\.id)) }
    // Pinned above the unfiltered list, not part of what the filters narrow: the stored row when
    // the note exists, a stand-in until its first open
    state.noteToSelf =
      !isSearchActive && currentFilter == .all
      ? allConversations.first { $0.isNoteToSelf } ?? .noteToSelf() : nil
    state.currentFilter = currentFilter
    state.searchQuery = searchQuery
    state.isSearchActive = isSearchActive
  }

  /// Sets the query, Android's `searchQuery.value = query`, and starts its debounce again when it
  /// changed: a `StateFlow` drops a value equal to the one it holds.
  private func setSearchQuery(_ query: String) {
    guard !KotlinText.equals(query, searchQuery) else { return }
    searchQuery = query
    restartDebounce()
  }

  /// Waits `searchDebounceDelay` from now for the query as it is, in place of a wait still
  /// running.
  private func restartDebounce() {
    debounceJob?.cancel()
    let query = searchQuery
    debounceJob = launchWithErrorHandling { [self] in
      try await clock.sleep(for: Self.searchDebounceDelay)
      debouncedSearchQueryChanged(to: query)
      checkHiddenCode(query)
    }
  }

  /// Asks whether `query`, the debounced one, is the secret code, for every non-blank query and
  /// whatever its shape. The three searches never see the answer. The row it shows lasts as long as
  /// the query stays what was checked: an edit drops it at once, so the same query settling again
  /// after an edit and its undo is answered again (this is not distinct).
  private func checkHiddenCode(_ query: String) {
    hiddenCodeJob?.cancel()
    hiddenCodeJob = nil
    let candidate = KotlinText.trim(query)
    guard isSearchActive, !KotlinText.isBlank(candidate) else {
      state.showHiddenChatsRow = false
      return
    }
    hiddenCodeJob = launchWithErrorHandling { [self] in
      // A failed check is no match, and the answer of a cancelled one is dropped below
      let isCode = (try? await matchHiddenCodeUseCase(candidate)) ?? false
      try Task.checkCancellation()
      // Still the query on screen: an edit made while the answer was coming drops it
      state.showHiddenChatsRow =
        isCode && isSearchActive && KotlinText.equals(KotlinText.trim(searchQuery), candidate)
    }
  }

  /// The row of the hidden chats goes away at once, and an answer still coming is dropped.
  private func dropHiddenChatsRow() {
    hiddenCodeJob?.cancel()
    hiddenCodeJob = nil
    state.showHiddenChatsRow = false
  }

  /// The debounced query took `query`: what follows it runs again, unless it is the query it
  /// held (`distinctUntilChanged`).
  private func debouncedSearchQueryChanged(to query: String) {
    if let debouncedSearchQuery, KotlinText.equals(debouncedSearchQuery, query) { return }
    debouncedSearchQuery = query
    refilter()
    restartSearches()
  }

  /// A search input changed, the search filter, the debounced query or the search mode: both
  /// searches start again.
  private func restartSearches() {
    restartPeopleSearch()
    restartMessageSearch()
  }

  /// `setupSearchFiltering`: the people whose names match the query, trimmed, when that is not
  /// blank, with the People filter on, and no one otherwise. A failed search empties the results
  /// and raises `ChatsUiState.searchFailed`.
  private func restartPeopleSearch() {
    guard let debouncedSearchQuery else { return }
    let query = KotlinText.trim(debouncedSearchQuery)
    peopleSearchJob?.cancel()
    peopleSearchJob = nil
    peopleSearchFailed = false
    guard isSearchActive && !KotlinText.isBlank(query) && searchFilter == .people else {
      searchResults = []
      updateUiState()
      return
    }
    peopleSearchJob = launchWithErrorHandling { [self] in
      do {
        for try await results in try await searchPeopleUseCase(.init(query: query)) {
          try Task.checkCancellation()
          searchResults = results
          updateUiState()
        }
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        // The search says it failed: an empty answer would read as "no results"
        log.warning("Search people flow error: \(errorTypeName(error))")
        searchResults = []
        peopleSearchFailed = true
        updateUiState()
      }
    }
  }

  /// `setupMessageSearchFiltering`: the messages that match a query that is not blank, in direct
  /// chats with the Messages filter on and in groups with the Groups filter on, and none
  /// otherwise. It searches every message, not only the last of each conversation.
  private func restartMessageSearch() {
    guard let query = debouncedSearchQuery else { return }
    messageSearchJob?.cancel()
    messageSearchJob = nil
    let conversationType: ConversationType? =
      switch searchFilter {
      case .messages: .direct
      case .groups: .group
      case .people: nil
      }
    messageSearchFailed = false
    guard isSearchActive && !KotlinText.isBlank(query), let conversationType else {
      messageSearchResults = []
      updateUiState()
      return
    }
    messageSearchJob = launchWithErrorHandling { [self] in
      do {
        for try await results in try await searchMessagesUseCase(
          .init(query: query, conversationType: conversationType))
        {
          try Task.checkCancellation()
          messageSearchResults = results
          updateUiState()
        }
      } catch is CancellationError {
        throw CancellationError()
      } catch {
        log.warning("Message search flow error: \(errorTypeName(error))")
        messageSearchResults = []
        messageSearchFailed = true
        updateUiState()
      }
    }
  }

  /// Copies the inputs into the state.
  private func updateUiState() {
    state.currentFilter = currentFilter
    state.searchQuery = searchQuery
    state.isSearchActive = isSearchActive
    state.searchFilter = searchFilter
    state.recentContacts = recentContacts
    state.searchResults = searchResults
    state.messageSearchResults = messageSearchResults
    state.searchFailed =
      switch searchFilter {
      case .people: peopleSearchFailed
      case .messages, .groups: messageSearchFailed
      }
  }

  /// The retry of a failed search: the same query, asked again.
  public func onRetrySearch() {
    restartSearches()
  }

  // MARK: Filters and search mode

  /// A chat filter was picked: All, Messages, Groups or Unread.
  public func onFilterSelected(_ filter: ChatFilter) {
    currentFilter = filter
    keptUnreadIds = []
    refilter()
  }

  /// A search filter was picked: Messages, Groups or People.
  public func onSearchFilterSelected(_ searchFilter: SearchFilter) {
    let changed = searchFilter != self.searchFilter
    self.searchFilter = searchFilter
    if changed {
      refilter()
      restartSearches()
    }
    updateUiState()
  }

  /// The search icon was tapped: the tab searches.
  public func onSearchActivated() {
    setSearchActive(true)
    state.isSearchActive = true
  }

  /// The search was left: the query is cleared too.
  public func onSearchDeactivated() {
    setSearchActive(false)
    setSearchQuery("")
    dropHiddenChatsRow()
    state.isSearchActive = false
    state.searchQuery = ""
  }

  /// The query was edited. The state shows it at once; the filtering and the searches take it
  /// once it has stayed unchanged for `searchDebounceDelay`.
  public func onSearchQueryChanged(_ query: String) {
    setSearchQuery(query)
    dropHiddenChatsRow()
    state.searchQuery = query
  }

  /// The query was cleared, and the tab keeps searching.
  public func onClearSearch() {
    setSearchQuery("")
    dropHiddenChatsRow()
    state.searchQuery = ""
  }

  /// Sets the search mode, Android's `isSearchActive.value`, and recomputes what reads it when it
  /// changed.
  private func setSearchActive(_ active: Bool) {
    guard active != isSearchActive else { return }
    isSearchActive = active
    refilter()
    restartSearches()
  }

  // MARK: Navigation

  /// A conversation's row was tapped. While the list is selecting, the tap toggles the row.
  public func onConversationClicked(_ conversationId: String) {
    if let conversation = allConversations.first(where: { $0.id == conversationId }),
      selection.onRowTap(conversation)
    {
      return
    }
    eventSource.send(.openChat(conversationId: conversationId))
  }

  /// The "Hidden chats" row was tapped: the hidden list is revealed, the search is closed and
  /// cleared, and the list opens.
  public func onHiddenChatsRowClicked() {
    hiddenReveal.reveal()
    onSearchDeactivated()
    eventSource.send(.openHiddenChats)
  }

  /// The "Archived" row was tapped.
  public func onArchivedRowClicked() {
    eventSource.send(.openArchivedChats)
  }

  /// The chat list is on screen: whatever the hidden list was showing is concealed again.
  public func onChatListShown() {
    hiddenReveal.conceal()
  }

  /// "Select all" in the selection bar: every row the list shows, the stored note to self
  /// included.
  public func onSelectAllClicked() {
    let note = state.noteToSelf.flatMap { state.noteToSelfExists ? $0 : nil }
    selection.selectAll([note].compactMap { $0 } + state.filteredConversations)
  }

  /// A message the search found was tapped: its chat opens at the message.
  public func onMessageSearchResultClicked(_ result: MessageSearchResult) {
    eventSource.send(
      .openChatAtMessage(conversationId: result.conversationId, messageId: result.messageId))
  }

  /// The "+" button was tapped: it offers the choice between a one-to-one chat, a group, a
  /// whistle and the note to self.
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

  /// "New group": the app-wide create-group modal, which opens the member picker once the group
  /// exists.
  public func onNewGroupSelected() {
    state.showNewChatChooser = false
    newConversationRoutes.newGroup()
  }

  /// The pinned note to self was tapped. While the list is selecting, the tap toggles the stored
  /// row; the stand-in, before the note exists, cannot be selected.
  public func onNoteToSelfClicked() {
    if selection.state.isSelecting {
      if let note = state.noteToSelf, state.noteToSelfExists { selection.onRowTap(note) }
      return
    }
    openNoteToSelf()
  }

  /// "Note to self" in the chooser: the same row the list pins.
  public func onNewNoteToSelfSelected() {
    state.showNewChatChooser = false
    openNoteToSelf()
  }

  /// Opens the note to self, creating its conversation the first time. A tap while the first one
  /// is still being answered is ignored (`NewConversationRoutes.openNoteToSelf`). A failure to
  /// create it opens nothing, and a hidden note opens only for the secret code.
  private func openNoteToSelf() {
    launchWithErrorHandling { [self] in
      try await newConversationRoutes.openNoteToSelf(askCode: selection.askCode)
    }
  }

  /// "New whistle": the organisation directory, where a whistle starts.
  public func onNewWhistleSelected() {
    state.showNewChatChooser = false
    newConversationRoutes.newWhistle()
  }

  /// Reads the profile and follows the streams again. Android starts a second collector of each
  /// stream beside the first; here the new one replaces it.
  public func onRefresh() {
    keptUnreadIds = []
    for job in streamJobs { job.cancel() }
    streamJobs = []
    loadData()
    loadRecentContacts()
  }

  // MARK: Selection and the sheet of a recent contact

  /// A conversation's row was long-pressed: the list enters selection mode with it selected, or
  /// toggles it when it is selecting already. The sheet is only for a recent contact
  /// (`onRecentContactLongPressed(_:)`).
  public func onConversationLongPressed(_ conversation: Conversation) {
    selection.onLongPress(conversation)
  }

  /// Opens the chat behind a recent contact or a person the search found.
  ///
  /// Both lists are built from existing direct conversations, so the lookup normally finds one. A
  /// miss means the conversation was deleted underneath the list; there is nothing to open, so
  /// the tap is dropped rather than opening a chat that does not exist.
  ///
  /// A tap while an earlier tap's lookup runs is ignored, so a double tap opens the chat once.
  /// The guard is set before the job starts, as the job starts a main-actor turn later, and is
  /// cleared when the lookup ends in any way: found, not found, failed or cancelled. Only
  /// `clear()` can stop the job before its body runs, and that ends the screen for good.
  public func onContactClicked(_ contact: RecentContact) {
    guard !isOpeningContact else { return }
    isOpeningContact = true

    launchWithErrorHandling { [self] in
      defer { isOpeningContact = false }
      guard let conversation = try await getConversationForContactUseCase(contact.userId) else {
        log.warning("Tapped contact has no conversation to open")
        return
      }
      eventSource.send(.openChat(conversationId: conversation.id))
    }
  }

  /// A recent contact was long-pressed: the menu of their conversation opens.
  ///
  /// The stored conversation is looked up first, so the menu's mute state is real and its actions
  /// address a row that exists: every action in the menu addresses a conversation by id, and one
  /// built from the contact alone would carry an id nothing in the database matches. No
  /// conversation, no menu, as `onContactClicked(_:)` drops a miss.
  public func onRecentContactLongPressed(_ contact: RecentContact) {
    launchWithErrorHandling { [self] in
      guard let conversation = try await getConversationForContactUseCase(contact.userId) else {
        log.warning("Long-pressed contact has no conversation to act on")
        return
      }
      state.chatMenuState = ChatMenuUiState(
        shouldShowModal: true, selectedConversation: conversation)
    }
  }

  public func onChatMenuDismissed() {
    state.chatMenuState = ChatMenuUiState(shouldShowModal: false, selectedConversation: nil)
  }

  /// An entry of the recent contact's sheet: the same actions, rules and confirmations as the
  /// selection bar, applied to the one row the sheet is for. The sheet closes in the same call, so a
  /// second tap finds no conversation selected.
  public func onChatMenuActionClicked(_ action: ConversationAction) {
    guard let conversation = state.chatMenuState.selectedConversation else { return }
    onChatMenuDismissed()
    selection.actOn(conversation, action)
  }
}
