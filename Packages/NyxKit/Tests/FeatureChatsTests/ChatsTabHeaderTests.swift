import NyxDesignSystem
import NyxDomain
import NyxTestSupport
import SwiftUI
import Testing

@testable import FeatureChats

@MainActor
struct ChatsTabHeaderTests {
  /// The height of the large title, as the screen with no chat draws it.
  private var largeTitle: Int {
    TabScreenHost(
      ChatsStateView(
        state: ChatsUiState(isLoadingUser: false), bottomContentPadding: 80,
        actions: ChatsActions())
    ).titleInkHeight
  }

  private func host(
    _ count: Int, _ change: (inout ChatsUiState) -> Void = { _ in }
  ) -> TabScreenHost {
    var state = ChatsUiState(
      filteredConversations: (0..<count).map {
        ChatsTestData.mockConversation("chat-\($0)", "Chat \($0)")
      },
      directMessageCount: count, groupCount: 1, isLoadingUser: false)
    change(&state)
    return TabScreenHost(
      ChatsStateView(state: state, bottomContentPadding: 80, actions: ChatsActions()))
  }

  @Test("the title over the chats is large at their top and small once they are scrolled")
  func shrinksOnScroll() {
    let large = largeTitle
    let chats = host(30)
    let atTop = chats.titleInkHeight
    // The filter row rests out of sight, and it is the list that is at its top
    let resting = chats.scrolled
    chats.scroll(to: resting + 300)

    #expect(atTop == large)
    #expect(resting > 20)
    #expect(chats.titleInkHeight < large - 6)
  }

  @Test("a few chats leave the title large however far they are dragged")
  func fewChatsStayLarge() {
    let large = largeTitle
    let chats = host(2)
    chats.scroll(to: chats.scrolled + 200)

    #expect(chats.titleInkHeight == large)
  }

  @Test("a chosen filter's row stays right under the small header")
  func pinnedFilterRow() throws {
    let chats = host(30) { $0.currentFilter = .messages }
    // The column of the Groups chip, which no chat row draws in
    let resting = try #require(chats.firstInk(leading: 230, trailing: 310))
    chats.scroll(to: 300)
    let pinned = try #require(chats.firstInk(leading: 230, trailing: 310))
    chats.scroll(to: 307)

    #expect(chats.firstInk(leading: 230, trailing: 310) == pinned)
    // It went up with the bottom of the header
    #expect(pinned < resting - 8)
  }
}
