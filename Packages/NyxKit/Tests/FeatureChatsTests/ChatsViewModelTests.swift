import NyxDesignSystem
import NyxDomain
import NyxFoundation
import NyxTestSupport
import Testing
import os

@testable import FeatureChats

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ChatsViewModelTests {
  private let fixture = ChatsFixture()

  @Test("the names of members who left reach the state for the group previews")
  func leftMemberNames() async {
    // Given - Carol has left a group, so she is no participant any more
    let names = ["group-1": ["did:key:zCarol": "Carol"]]
    fixture.getLeftGroupMemberNames.stub(answer: { TestStreams.of(names) })

    // When - ViewModel loads data
    let viewModel = await fixture.loadedViewModel()

    // Then - The chat list can still name her as the sender of her last message
    #expect(viewModel.state.leftGroupMemberNames == names)
  }

  @Test("the groups whose creator removed us reach the state for their Removed chip")
  func removedGroups() async {
    // Given - The creator of group-1 removed us
    fixture.getGroupsWeWereRemovedFrom.stub(answer: { TestStreams.of(Set(["group-1"])) })

    // When - ViewModel loads data
    let viewModel = await fixture.loadedViewModel()

    // Then - The chat list can mark the row "Removed" rather than "Left"
    #expect(viewModel.state.removedGroupIds == ["group-1"])
  }

  @Test("successful user profile load updates display name")
  func profileLoads() async {
    // Given - Successful user profile
    fixture.getUserProfile.stub(.success(ChatsTestData.user("Alice Johnson")))
    fixture.stubConversations([])

    // When - ViewModel loads data
    let viewModel = await fixture.loadedViewModel()

    // Then - Display name is updated
    let state = viewModel.state
    #expect(state.displayName == "Alice Johnson", "Should show user display name")
    #expect(!state.isLoadingUser, "Should not be loading user")
    #expect(fixture.getUserProfile.callCount == 1)
  }

  @Test("no user profile leaves the display name empty")
  func noUser() async {
    // Given - No user profile
    fixture.getUserProfile.stub(.noUser)
    fixture.stubConversations([])

    // When - ViewModel loads data
    let viewModel = await fixture.loadedViewModel()

    // Then - Fallback display name is used
    let state = viewModel.state
    #expect(state.displayName.isEmpty, "Should use no name")
    #expect(!state.isLoadingUser, "Should not be loading user")
  }

  @Test("empty conversations shows empty state")
  func emptyConversations() async {
    // Given - Empty conversations list
    fixture.stubConversations([])

    // When - ViewModel loads conversations
    let viewModel = await fixture.loadedViewModel()

    // Then - Empty state is shown
    let state = viewModel.state
    #expect(state.hasNoConversationsAtAll, "Should have no conversations")
    #expect(state.filteredConversations.isEmpty, "Conversations should be empty")
    #expect(!state.isLoadingConversations, "Should not be loading conversations")
    #expect(fixture.getConversations.callCount == 1)
  }

  @Test("conversations loaded successfully")
  func conversationsLoad() async {
    // Given - Mock conversations and user profile
    fixture.stubConversations([
      ChatsTestData.mockConversation("1", "John Doe"),
      ChatsTestData.mockConversation("2", "Jane Smith"),
    ])

    // When - ViewModel loads conversations
    let viewModel = await fixture.loadedViewModel()

    // Then - Conversations are loaded
    let state = viewModel.state
    #expect(state.filteredConversations.count == 2, "Should have 2 conversations")
    #expect(!state.hasNoConversationsAtAll, "Should have conversations")
    #expect(!state.isLoadingConversations, "Should not be loading")
  }

  @Test("onRefresh reloads all data")
  func refreshReloads() async {
    // Given - ViewModel with loaded data
    let viewModel = await fixture.loadedViewModel()

    // When - Refresh is triggered
    viewModel.onRefresh()
    await advanceUntilIdle(viewModel, clock: fixture.clock)

    // Then - Use cases are called again
    #expect(fixture.getUserProfile.callCount == 2)
    #expect(fixture.getConversations.callCount == 2)
  }

  @Test("onStartNewChat is handled without errors")
  func startNewChat() async {
    // Given - ViewModel with loaded state
    let viewModel = await fixture.loadedViewModel()

    // When - Start new chat is triggered
    viewModel.onStartNewChat()

    // Then - No errors occur, and the chooser opens
    #expect(viewModel.error == nil)
    #expect(viewModel.state.showNewChatChooser)
  }

  @Test("onFilterSelected updates current filter and triggers filtering")
  func filterSelected() async {
    // Given - ViewModel with initial state
    let viewModel = await fixture.loadedViewModel()

    // When - Select MESSAGES filter
    viewModel.onFilterSelected(.messages)
    await advanceUntilIdle(viewModel, clock: fixture.clock)

    // Then - Verify filter updated and conversations filtered
    let state = viewModel.state
    #expect(state.currentFilter == .messages, "Should update to MESSAGES filter")
    #expect(
      state.filteredConversations.allSatisfy { $0.type == .direct },
      "Should have filtered conversations")
  }

  @Test("onSearchQueryChanged updates search query and triggers filtering")
  func searchQueryChanged() async {
    // Given - ViewModel with the real filtering for search
    let searchQuery = "Alice"
    let filteredResults = ChatsTestData.testConversations.filter {
      KotlinText.containsIgnoringCase($0.displayName, searchQuery)
    }
    let viewModel = await fixture.loadedViewModel()

    // When - Activate search and update search query
    viewModel.onSearchActivated()
    viewModel.onSearchQueryChanged(searchQuery)

    // Advance time to handle debounce delay
    await fixture.settleQuery(viewModel)

    // Then - Verify search query updated and filtering applied
    let state = viewModel.state
    #expect(state.searchQuery == searchQuery, "Should update search query")
    #expect(
      state.filteredConversations.count == filteredResults.count, "Should have filtered results")
    #expect(filteredResults.count == 1)
  }

  @Test("combined search filter and search query work together correctly")
  func combinedSearch() async {
    // Given - While search is active the search filter (Messages/Groups/People) drives
    // conversation filtering, not the chat filter chips - those are hidden in search mode.
    let searchQuery = "Team"
    let expectedResults = ChatsTestData.testConversations.filter {
      $0.type == .group && KotlinText.containsIgnoringCase($0.displayName, searchQuery)
    }
    let viewModel = await fixture.loadedViewModel()

    // When - Apply both search filter and search query
    viewModel.onSearchActivated()
    viewModel.onSearchFilterSelected(.groups)
    viewModel.onSearchQueryChanged(searchQuery)

    // Advance time to handle debounce delay
    await fixture.settleQuery(viewModel)

    // Then - Verify combined filtering works
    let state = viewModel.state
    #expect(state.searchFilter == .groups, "Should have GROUPS search filter")
    #expect(state.searchQuery == searchQuery, "Should have search query")
    #expect(
      state.filteredConversations.count == expectedResults.count,
      "Should have combined filtered results")
    #expect(expectedResults.count == 1)
  }

  @Test("onConversationClicked navigates correctly")
  func conversationClicked() async {
    // Given - ViewModel instance
    var viewModel: ChatsViewModel? = fixture.makeViewModel()
    let log = ChatsEventLog(viewModel!)
    let testConversationId = "test-conversation-123"

    // When - Click on conversation
    viewModel!.onConversationClicked(testConversationId)
    viewModel = nil

    // Then - The chat opens
    #expect(await log.waitForEnd())
    #expect(log.events == [.openChat(conversationId: testConversationId)])
  }

  @Test("onSearchActivated sets search active state")
  func searchActivated() async {
    // Given - ViewModel with loaded data
    let viewModel = await fixture.loadedViewModel()

    // When - Activate search
    viewModel.onSearchActivated()
    await advanceUntilIdle(viewModel, clock: fixture.clock)

    // Then - Search state is activated
    let state = viewModel.state
    #expect(state.isSearchActive, "Should activate search")
    #expect(state.searchQuery == "", "Should have empty search query")
  }

  @Test("onSearchDeactivated clears search state")
  func searchDeactivated() async {
    // Given - ViewModel with active search and query
    let viewModel = await fixture.loadedViewModel()
    viewModel.onSearchActivated()
    viewModel.onSearchQueryChanged("test query")
    await advanceUntilIdle(viewModel, clock: fixture.clock)

    // When - Deactivate search
    viewModel.onSearchDeactivated()
    await advanceUntilIdle(viewModel, clock: fixture.clock)

    // Then - Search state is cleared
    let state = viewModel.state
    #expect(!state.isSearchActive, "Should deactivate search")
    #expect(state.searchQuery == "", "Should clear search query")
  }

  @Test("search state properties computed correctly")
  func searchStateProperties() async {
    // Given - ViewModel with various states
    let viewModel = await fixture.loadedViewModel()

    // Test 1: Initial state
    var state = viewModel.state
    #expect(!state.hasSearchQuery, "Should not have search query initially")
    #expect(!state.showSearchResults, "Should not show search results initially")
    #expect(!state.showSearchEmptyState, "Should not show search empty state initially")

    // Test 2: Search active with query that has results
    viewModel.onSearchActivated()
    viewModel.onSearchQueryChanged("Alice")

    // Advance time to handle debounce delay
    await fixture.settleQuery(viewModel)

    state = viewModel.state
    #expect(state.hasSearchQuery, "Should have search query")
    #expect(state.showSearchResults, "Should show search results")

    // Test 3: Search active with query but no results
    viewModel.onSearchQueryChanged("NonExistentName")

    // Advance time to handle debounce delay again
    await fixture.settleQuery(viewModel)

    state = viewModel.state
    #expect(state.showSearchEmptyState, "Should show search empty state")
  }

  @Test("onClearSearch clears query but keeps search active")
  func clearSearch() async {
    // Given - ViewModel with active search and query
    let viewModel = await fixture.loadedViewModel()
    viewModel.onSearchActivated()
    viewModel.onSearchQueryChanged("test query")
    await advanceUntilIdle(viewModel, clock: fixture.clock)

    // When - Clear search query
    viewModel.onClearSearch()
    await advanceUntilIdle(viewModel, clock: fixture.clock)

    // Then - Query is cleared but search remains active
    let state = viewModel.state
    #expect(state.isSearchActive, "Should keep search active")
    #expect(state.searchQuery == "", "Should clear search query")
  }

  @Test("the chat filters show over the conversations and leave in search")
  func filtersInSearch() async {
    let viewModel = await fixture.loadedViewModel()
    #expect(viewModel.state.shouldShowFilters, "Should show filters with conversations")

    viewModel.onSearchActivated()
    await advanceUntilIdle(viewModel, clock: fixture.clock)

    #expect(!viewModel.state.shouldShowFilters, "Should not show filters in search")
  }

  @Test("search filter selection updates state correctly")
  func searchFilterSelection() async {
    // Given - ViewModel with successful mocks
    let viewModel = await fixture.loadedViewModel()

    // When - Select GROUPS search filter
    viewModel.onSearchFilterSelected(.groups)
    await advanceUntilIdle(viewModel, clock: fixture.clock)

    // Then - Search filter is updated in state
    #expect(viewModel.state.searchFilter == .groups, "Should update search filter to GROUPS")
  }

  @Test("recent contacts loaded successfully on initialization")
  func recentContactsLoad() async {
    // Given - Mock recent contacts
    let mockContacts = [
      ChatsTestData.contact("user1", "Alice"), ChatsTestData.contact("user2", "Bob"),
    ]
    fixture.getRecentContacts.stub(answer: { TestStreams.of(mockContacts) })

    // When - ViewModel is created
    let viewModel = await fixture.loadedViewModel()

    // Then - Recent contacts are loaded
    let state = viewModel.state
    #expect(state.recentContacts.count == 2, "Should load 2 recent contacts")
    #expect(state.recentContacts.first?.displayName == "Alice", "Should load Alice first")
    #expect(state.recentContacts.last?.displayName == "Bob", "Should load Bob second")
    #expect(fixture.getRecentContacts.callCount == 1)
  }

  @Test("search state computed properties work correctly")
  func searchComputedProperties() async {
    // Given - ViewModel with loaded data
    let viewModel = await fixture.loadedViewModel()

    // Test 1: Initial state
    var state = viewModel.state
    #expect(!state.shouldShowSearchFilters, "Should not show search filters initially")
    #expect(!state.shouldShowRecentContacts, "Should not show recent contacts initially")
    #expect(!state.shouldShowPeopleResults, "Should not show people results initially")

    // Test 2: Search active, People filter, no query - should show recent contacts
    viewModel.onSearchActivated()
    viewModel.onSearchFilterSelected(.people)
    await advanceUntilIdle(viewModel, clock: fixture.clock)

    state = viewModel.state
    #expect(state.shouldShowSearchFilters, "Should show search filters when search active")
    #expect(
      state.shouldShowRecentContacts, "Should show recent contacts with People filter and no query")
    #expect(!state.shouldShowPeopleResults, "Should not show people results without query")

    // Test 3: Search active, People filter, with query - should show search results
    viewModel.onSearchQueryChanged("Alice")
    await advanceUntilIdle(viewModel, clock: fixture.clock)

    state = viewModel.state
    #expect(state.shouldShowSearchFilters, "Should show search filters when search active")
    #expect(!state.shouldShowRecentContacts, "Should not show recent contacts with query")
    #expect(state.shouldShowPeopleResults, "Should show people results with query")
  }

  @Test("people search integration works correctly")
  func peopleSearch() async {
    // Given - Mock people search results
    let searchQuery = "Alice"
    let mockResults = [
      ChatsTestData.contact("user1", "Alice Johnson"),
      ChatsTestData.contact("user2", "Alice Smith"),
    ]
    fixture.searchPeople.stub(answer: { params in
      params.query == searchQuery ? TestStreams.of(mockResults) : TestStreams.of([RecentContact]())
    })
    let viewModel = await fixture.loadedViewModel()

    // When - Activate search, select People filter, and search
    viewModel.onSearchActivated()
    viewModel.onSearchFilterSelected(.people)
    viewModel.onSearchQueryChanged(searchQuery)

    // Advance time to handle debounce delay
    await fixture.settleQuery(viewModel)

    // Then - Search results are loaded
    let state = viewModel.state
    #expect(state.searchResults.count == 2, "Should have search results")
    #expect(state.searchResults.first?.displayName == "Alice Johnson", "Should have Alice Johnson")
    #expect(state.searchResults.last?.displayName == "Alice Smith", "Should have Alice Smith")
    #expect(state.shouldShowPeopleResults, "Should show people results")
    #expect(fixture.searchPeople.calls == [.init(query: searchQuery)])
  }

  // MARK: Selection: delete, mute, contact tap

  @Test("a long press selects the row and opens no sheet")
  func longPressSelects() async {
    // Given
    let viewModel = await fixture.loadedViewModel()

    // When
    viewModel.onConversationLongPressed(ChatsTestData.testConversations[0])

    // Then
    let selection = viewModel.selection.state
    #expect(selection.isSelecting)
    #expect(selection.selectedIds == ["1"])
    #expect(selection.actions == [.unpin, .mute, .archive, .markRead, .hide, .delete])
    #expect(viewModel.state.chatMenuState == ChatMenuUiState())
    #expect(!viewModel.state.isAnyModalShowing)
  }

  @Test("a delete asks one confirmation, then deletes the selected conversation")
  func deleteConfirmed() async {
    // Given - the row is selected and delete is asked for
    let viewModel = await fixture.loadedViewModel()
    viewModel.onConversationLongPressed(ChatsTestData.testConversations[0])
    viewModel.selection.onAction(.delete)
    await advanceUntilIdle(viewModel, clock: fixture.clock)

    // Then - nothing is deleted until the user confirms
    #expect(fixture.deleteConversation.calls.isEmpty)
    #expect(viewModel.selection.state.pendingConfirmation == .delete)
    #expect(viewModel.selection.state.hasDialog)

    // When
    viewModel.selection.onConfirm()
    await viewModel.selection.idle()

    // Then
    #expect(fixture.deleteConversation.calls.map(\.conversationId) == ["1"])
    #expect(viewModel.selection.state == ConversationSelectionState())
  }

  @Test("a dismissed confirmation deletes nothing and keeps the selection")
  func deleteDismissed() async {
    // Given
    let viewModel = await fixture.loadedViewModel()
    viewModel.onConversationLongPressed(ChatsTestData.testConversations[0])
    viewModel.selection.onAction(.delete)

    // When
    viewModel.selection.onDismissConfirm()
    await viewModel.selection.idle()

    // Then
    #expect(fixture.deleteConversation.calls.isEmpty)
    #expect(viewModel.selection.state.selectedIds == ["1"])
    #expect(viewModel.selection.state.pendingConfirmation == nil)
  }

  @Test("Mute mutes the selected conversation and leaves selection mode")
  func mute() async {
    // Given
    let viewModel = await fixture.loadedViewModel()
    viewModel.onConversationLongPressed(ChatsTestData.testConversations[0])

    // When
    viewModel.selection.onAction(.mute)
    viewModel.selection.onMuteDuration(.always)
    await viewModel.selection.idle()

    // Then
    #expect(
      fixture.rig.messages.calls.contains(
        .setConversationsMuted(conversationIds: ["1"], mutedUntil: .max)))
    #expect(!viewModel.selection.state.isSelecting)
  }

  @Test("Unmute unmutes the selected conversations together")
  func unmute() async {
    // Given two muted rows selected
    var muted = ChatsTestData.testConversations
    muted[0].mutedUntil = .max
    muted[1].mutedUntil = .max
    fixture.stubConversations(muted)
    let viewModel = await fixture.loadedViewModel()
    viewModel.onConversationLongPressed(muted[0])
    viewModel.onConversationClicked("2")

    // When
    viewModel.selection.onAction(.unmute)
    await viewModel.selection.idle()

    // Then
    #expect(
      fixture.rig.messages.calls.contains(
        .setConversationsMuted(conversationIds: ["1", "2"], mutedUntil: nil)))
  }

  @Test("a tap toggles a row while the list is selecting, and opens the chat otherwise")
  func tapWhileSelecting() async {
    // Given
    var viewModel: ChatsViewModel? = await fixture.loadedViewModel()
    let log = ChatsEventLog(viewModel!)

    // When a row is selected, a tap on another toggles it, and a tap on the first leaves the mode
    viewModel!.onConversationLongPressed(ChatsTestData.testConversations[0])
    viewModel!.onConversationClicked("2")
    #expect(viewModel!.selection.state.selectedIds == ["1", "2"])
    viewModel!.onConversationClicked("1")
    viewModel!.onConversationClicked("2")
    #expect(!viewModel!.selection.state.isSelecting)
    viewModel!.onConversationClicked("3")
    await advanceUntilIdle(viewModel!, clock: fixture.clock)
    viewModel = nil

    // Then only the last tap opened a chat
    #expect(await log.waitForEnd())
    #expect(log.events == [.openChat(conversationId: "3")])
  }

  @Test("Select all selects every row the list shows")
  func selectAll() async {
    // Given
    let viewModel = await fixture.loadedViewModel()
    viewModel.onConversationLongPressed(ChatsTestData.testConversations[0])

    // When
    viewModel.onSelectAllClicked()

    // Then
    #expect(viewModel.selection.state.selectedIds == ["1", "2", "3"])
    #expect(viewModel.selection.state.count == 3)
  }

  @Test("a conversation that goes away leaves the selection, and the last one ends the mode")
  func rowsChangeUnderTheSelection() async {
    // Given two rows selected
    let viewModel = await fixture.loadedViewModel()
    viewModel.onConversationLongPressed(ChatsTestData.testConversations[0])
    viewModel.onConversationClicked("2")

    // When the stream drops one, then the other
    fixture.stubConversations([
      ChatsTestData.testConversations[1], ChatsTestData.testConversations[2],
    ])
    viewModel.onRefresh()
    await advanceUntilIdle(viewModel, clock: fixture.clock)
    #expect(viewModel.selection.state.selectedIds == ["2"])
    fixture.stubConversations([ChatsTestData.testConversations[2]])
    viewModel.onRefresh()
    await advanceUntilIdle(viewModel, clock: fixture.clock)

    // Then
    #expect(!viewModel.selection.state.isSelecting)
  }

  @Test("onContactClicked opens the contact's conversation")
  func contactClicked() async {
    // Given
    let contact = ChatsTestData.contact("alice", "Alice Johnson")
    fixture.getConversationForContact.stub(answer: { userId in
      userId == "alice" ? ChatsTestData.testConversations[0] : nil
    })
    var viewModel: ChatsViewModel? = await fixture.loadedViewModel()
    let log = ChatsEventLog(viewModel!)

    // When
    viewModel!.onContactClicked(contact)
    await advanceUntilIdle(viewModel!, clock: fixture.clock)
    viewModel = nil

    // Then
    #expect(await log.waitForEnd())
    #expect(log.events == [.openChat(conversationId: "1")])
  }

  @Test("onContactClicked drops the tap when the contact has no conversation")
  func contactWithoutConversation() async {
    // Given - the conversation went away between the list being built and the tap landing
    let contact = ChatsTestData.contact("ghost", "Ghost")
    fixture.getConversationForContact.stub(nil)
    var viewModel: ChatsViewModel? = await fixture.loadedViewModel()
    let log = ChatsEventLog(viewModel!)

    // When
    viewModel!.onContactClicked(contact)
    await advanceUntilIdle(viewModel!, clock: fixture.clock)
    viewModel = nil

    // Then - no navigation to a dead route
    #expect(await log.waitForEnd())
    #expect(log.events.isEmpty)
    #expect(fixture.getConversationForContact.calls == ["ghost"])
  }

  @Test("onRecentContactLongPressed prefers the stored conversation over a synthetic stand-in")
  func recentContactLongPressed() async {
    // Given
    let contact = ChatsTestData.contact("alice", "Alice Johnson")
    fixture.getConversationForContact.stub(answer: { userId in
      userId == "alice" ? ChatsTestData.testConversations[0] : nil
    })
    let viewModel = await fixture.loadedViewModel()

    // When
    viewModel.onRecentContactLongPressed(contact)
    await advanceUntilIdle(viewModel, clock: fixture.clock)

    // Then - the sheet acts on the real row, so its actions address something that exists
    let state = viewModel.state
    #expect(state.chatMenuState.shouldShowModal, "Sheet should be showing")
    #expect(state.chatMenuState.selectedConversation?.id == "1")
    #expect(!viewModel.selection.state.isSelecting)
  }

  @Test("an action of the recent contact's sheet runs through the selection and closes the sheet")
  func sheetAction() async {
    // Given
    fixture.getConversationForContact.stub(ChatsTestData.testConversations[0])
    let viewModel = await fixture.loadedViewModel()
    viewModel.onRecentContactLongPressed(ChatsTestData.contact("alice", "Alice Johnson"))
    await advanceUntilIdle(viewModel, clock: fixture.clock)

    // When
    viewModel.onChatMenuActionClicked(.mute)
    viewModel.selection.onMuteDuration(.always)
    await viewModel.selection.idle()

    // Then
    #expect(viewModel.state.chatMenuState == ChatMenuUiState())
    #expect(
      fixture.rig.messages.calls.contains(
        .setConversationsMuted(conversationIds: ["1"], mutedUntil: .max)))
    // A sheet action never shows the list's selection mode
    #expect(!viewModel.selection.state.isSelecting)
  }

  @Test("the sheet's delete asks the same confirmation, over the list")
  func sheetDelete() async {
    // Given
    fixture.getConversationForContact.stub(ChatsTestData.testConversations[0])
    let viewModel = await fixture.loadedViewModel()
    viewModel.onRecentContactLongPressed(ChatsTestData.contact("alice", "Alice Johnson"))
    await advanceUntilIdle(viewModel, clock: fixture.clock)

    // When
    viewModel.onChatMenuActionClicked(.delete)

    // Then
    #expect(viewModel.selection.state.pendingConfirmation == .delete)
    #expect(!viewModel.selection.state.isSelecting)
    viewModel.selection.onConfirm()
    await viewModel.selection.idle()
    #expect(fixture.deleteConversation.calls.map(\.conversationId) == ["1"])
  }

  @Test("onRecentContactLongPressed opens no menu when the contact has no conversation")
  func recentContactWithoutConversation() async {
    // Given
    let contact = ChatsTestData.contact("newbie", "New Person")
    fixture.getConversationForContact.stub(nil)
    let viewModel = await fixture.loadedViewModel()

    // When
    viewModel.onRecentContactLongPressed(contact)
    await advanceUntilIdle(viewModel, clock: fixture.clock)

    // Then - every action in that menu addresses a conversation by id, and there is none
    let state = viewModel.state
    #expect(
      !state.chatMenuState.shouldShowModal,
      "Menu must not open over a conversation that does not exist")
    #expect(state.chatMenuState.selectedConversation == nil)
  }

  @Test("the strip follows where the messages of a linked device are, and a tap tries now")
  func followsTheOwedHistory() async {
    let history = FakeHistoryWatching()
    var fixture = ChatsFixture()
    fixture.owedHistory = history
    let viewModel = fixture.makeViewModel()
    viewModel.onAppear()

    history.set(.waiting)
    #expect(await waitUntil { viewModel.state.history == .waiting })
    viewModel.onHistoryClicked()
    history.set(.settled)

    #expect(history.tries == 1)
    #expect(await waitUntil { viewModel.state.history == .settled })
  }
}
