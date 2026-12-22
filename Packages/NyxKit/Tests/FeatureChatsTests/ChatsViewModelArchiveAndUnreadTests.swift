import NyxDomain
import NyxTestSupport
import Testing

@testable import FeatureChats

/// The archive and the Unread chip of the Chats tab.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ChatsViewModelArchiveAndUnreadTests {
  private let fixture = ChatsFixture()

  private func chats(archiving archivedIds: Set<String> = [], reading readIds: Set<String> = [])
    -> [Conversation]
  {
    ChatsTestData.testConversations.map { conversation in
      var row = conversation
      row.isArchived = archivedIds.contains(row.id)
      if readIds.contains(row.id) { row.unreadCount = 0 }
      return row
    }
  }

  @Test("an archived chat leaves the list and is counted for the Archived row")
  func archivedLeavesTheList() async {
    fixture.stubConversations(chats(archiving: ["1"]))
    let viewModel = await fixture.loadedViewModel()

    #expect(!viewModel.state.filteredConversations.contains { $0.id == "1" })
    #expect(viewModel.state.archivedCount == 1)
    #expect(viewModel.state.showArchivedRow)
  }

  @Test("the Archived row stays under every filter")
  func archivedRowUnderFilters() async {
    fixture.stubConversations(chats(archiving: ["1"]))
    let viewModel = await fixture.loadedViewModel()

    viewModel.onFilterSelected(.groups)

    #expect(viewModel.state.showArchivedRow)
  }

  @Test("a list of nothing but archived chats is not the empty state, and keeps its row")
  func onlyArchived() async {
    let archived = Set(ChatsTestData.testConversations.map(\.id))
    fixture.stubConversations(chats(archiving: archived))
    let viewModel = await fixture.loadedViewModel()

    #expect(viewModel.state.filteredConversations.isEmpty)
    #expect(!viewModel.state.hasNoConversationsAtAll)
    #expect(viewModel.state.showArchivedRow)
  }

  @Test("the search finds an archived chat, and the Archived row is gone while it runs")
  func searchFindsArchived() async {
    fixture.stubConversations(chats(archiving: ["1"]))
    let viewModel = await fixture.loadedViewModel()

    viewModel.onSearchActivated()
    viewModel.onSearchQueryChanged("Alice")
    await fixture.settleQuery(viewModel)

    #expect(viewModel.state.filteredConversations.map(\.id) == ["1"])
    #expect(!viewModel.state.showArchivedRow)
  }

  @Test("the Unread chip keeps the chats that are unread or marked, and shows with any unread chat")
  func unreadChip() async {
    var rows = chats(reading: ["1", "4"])
    rows[2].markedUnread = true
    fixture.stubConversations(rows)
    let viewModel = await fixture.loadedViewModel()
    #expect(viewModel.state.hasUnreadChats)

    viewModel.onFilterSelected(.unread)

    #expect(viewModel.state.filteredConversations.map(\.id) == [rows[2].id])
  }

  @Test("a chat read while the Unread chip is on stays until the filter is left")
  func readChatStays() async {
    let (stream, continuation) = AsyncThrowingStream.makeStream(of: [Conversation].self)
    fixture.getConversations.stub(answer: { stream })
    var unread = chats()
    unread[0].markedUnread = true
    continuation.yield(unread)
    let viewModel = fixture.makeViewModel()
    viewModel.onAppear()
    await fixture.settleQuery(viewModel, parkedJobs: 1)
    viewModel.onFilterSelected(.unread)
    let shown = viewModel.state.filteredConversations.map(\.id)
    #expect(shown.contains(unread[0].id))

    continuation.yield(chats(reading: [unread[0].id]))
    await fixture.settleQuery(viewModel, parkedJobs: 1)
    #expect(viewModel.state.filteredConversations.map(\.id) == shown)

    // The stream stays open, so the model never idles: the read list has landed once All shows it
    viewModel.onFilterSelected(.all)
    #expect(
      await waitUntil {
        viewModel.state.filteredConversations.first { $0.id == unread[0].id }?.hasUnreadMessages
          == false
      })
    viewModel.onFilterSelected(.unread)
    #expect(!viewModel.state.filteredConversations.map(\.id).contains(unread[0].id))
  }
}
