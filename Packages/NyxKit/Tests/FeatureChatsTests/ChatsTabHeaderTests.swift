import NyxDesignSystem
import NyxDomain
import NyxL10n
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
    TabScreenHost(
      ChatsStateView(
        state: chats(count, change), bottomContentPadding: 80, actions: ChatsActions()))
  }

  private func chats(
    _ count: Int, _ change: (inout ChatsUiState) -> Void = { _ in }
  ) -> ChatsUiState {
    var state = ChatsUiState(
      filteredConversations: (0..<count).map {
        ChatsTestData.mockConversation("chat-\($0)", "Chat \($0)")
      },
      directMessageCount: count, groupCount: 1, isLoadingUser: false)
    change(&state)
    return state
  }

  /// The tile of the first chat: the first tall run of ink under the header in its column.
  private func avatar(_ screen: TabScreenHost) -> ClosedRange<Int>? {
    var below = 130
    while let run = screen.inkRun(leading: 24, trailing: 60, below: below) {
      if run.count >= 30 { return run }
      below = run.upperBound + 1
    }
    return nil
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

  @Test("a few chats under a chosen filter cannot be scrolled, so the title stays large")
  func pinnedShortListStaysLarge() {
    let large = largeTitle
    let chats = host(2) { $0.currentFilter = .messages }
    chats.scroll(to: 200)

    #expect(chats.titleInkHeight == large)
  }

  @Test("the selection bar over a scrolled list leaves the chosen filter's row whole")
  func selectionBarCoversNoFilter() throws {
    let model = LiveChats(chats(30) { $0.currentFilter = .messages })
    let screen = TabScreenHost(LiveChatsView(model: model), statusBar: true)
    screen.scroll(to: 300)
    let chip = try #require(screen.inkRun(leading: 232, trailing: 280, below: 100))
    let row = try #require(screen.firstInk(leading: 24, trailing: 60, below: 300))

    model.selection.selectedIds = ["chat-20"]
    screen.settle()
    let selecting = try #require(screen.inkRun(leading: 232, trailing: 280, below: 100))

    #expect(selecting.count == chip.count)
    #expect(selecting.lowerBound > chip.lowerBound)
    #expect(screen.firstInk(leading: 24, trailing: 60, below: 300) == row)
  }

  @Test("the title stands where the other tabs put it, at the top and once scrolled")
  func titleStandsWhereEveryTabsDoes() {
    let chats = TabScreenHost(
      ChatsStateView(state: self.chats(30), bottomContentPadding: 80, actions: ChatsActions()),
      statusBar: true)
    let tab = TabScreenHost(PlainTab(), statusBar: true)
    #expect(
      chats.inkRun(leading: 0, trailing: 240, below: 59)
        == tab.inkRun(leading: 0, trailing: 240, below: 59))

    chats.scroll(to: chats.scrolled + 300)
    tab.scroll(to: 300)
    #expect(
      chats.inkRun(leading: 0, trailing: 240, below: 59)
        == tab.inkRun(leading: 0, trailing: 240, below: 59))
  }

  @Test("a strip that comes or goes while the chats rest at their top moves them, not the title")
  func stripAtRest() throws {
    let large = largeTitle
    let model = LiveChats(chats(30))
    let screen = TabScreenHost(LiveChatsView(model: model), statusBar: true)
    let first = try #require(avatar(screen))

    model.state.moveProgress = MailboxMigrationProgress(moved: 1, total: 4)
    screen.settle()
    let under = try #require(avatar(screen))
    #expect(screen.titleInkHeight == large)
    #expect(under.lowerBound > first.lowerBound + 30)
    #expect(under.count == first.count)

    model.state.moveProgress = nil
    screen.settle()
    #expect(screen.titleInkHeight == large)
    #expect(avatar(screen) == first)
  }

  @Test(
    "the chats of a linked device wait under a strip until the messages are here",
    arguments: [
      HistoryState.trying, .waiting, .needsTap, .asking, .failed, .noSpace, .receiving,
    ])
  func historyStrip(history: HistoryState) throws {
    let model = LiveChats(chats(30))
    let screen = TabScreenHost(LiveChatsView(model: model), statusBar: true)
    let first = try #require(avatar(screen))

    model.state.history = history
    screen.settle()
    #expect(try #require(avatar(screen)).lowerBound > first.lowerBound + 30)

    model.state.history = .settled
    screen.settle()
    #expect(avatar(screen) == first)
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

@MainActor
@Observable
private final class LiveChats {
  var state: ChatsUiState
  var selection = ConversationSelectionState()

  init(_ state: ChatsUiState) {
    self.state = state
  }
}

private struct LiveChatsView: View {
  let model: LiveChats

  var body: some View {
    ChatsStateView(
      state: model.state, selection: model.selection, bottomContentPadding: 80,
      actions: ChatsActions())
  }
}

/// A tab's header with nothing of its own, as the other tabs take it.
private struct PlainTab: View {
  @Environment(\.nyxTheme) private var theme

  var body: some View {
    TabHeaderScaffold(
      title: L10n.string(.chatsScreenTitle), titleColor: theme.colors.content,
      background: theme.colors.background
    ) {
      NyxIconButtonSpace()
    } content: {
      ScrollView {
        LazyVStack(spacing: 0) {
          ForEach(0..<30, id: \.self) { _ in Color.clear.frame(height: 60) }
        }
        .reportsTabScroll()
      }
      .underTabHeader()
    }
  }
}
