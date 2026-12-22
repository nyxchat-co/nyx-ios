import NyxDomain
import Testing

@testable import FeatureChat

/// Which bars the chat shows while messages are picked and a search is open: nyx-android's
/// `ChatScreen` tests selection before search for the top bar and the bottom one alike.
@MainActor
struct ChatBarsTests {
  @Test(
    "shows the selection's bars over the search's, and the search's over the chat's",
    arguments: [
      (true, true, ChatScreen.Bars.selection),
      (true, false, .selection),
      (false, true, .search),
      (false, false, .chat),
    ])
  func bars(_ selecting: Bool, _ searching: Bool, _ expected: ChatScreen.Bars) {
    var state = ChatUiState()
    state.isSearching = searching
    #expect(ChatScreen.bars(state, selecting: selecting) == expected)
  }
}
