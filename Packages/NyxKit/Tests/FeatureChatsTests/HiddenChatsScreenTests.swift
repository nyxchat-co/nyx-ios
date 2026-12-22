import NyxDesignSystem
import NyxDomain
import NyxL10n
import NyxTestSupport
import SwiftUI
import Testing
import ViewInspector

@testable import FeatureChats
@testable import NyxDesignSystem

/// The hidden list read through its view tree: the title and the way back, the rows, the empty
/// and loading states, and the selection's top bar and action bar with Unhide in place of Hide.
@MainActor
@Suite
struct HiddenChatsScreenTests {
  private let taps = Recorder<String>()

  private func conversation(_ id: String, _ name: String) -> Conversation {
    Conversation(
      id: id, name: name, participants: [], lastMessage: nil, unreadCount: 0, isPinned: false,
      createdAt: 0, updatedAt: 0, type: .group, status: .active, avatarUrl: nil,
      isHidden: true)
  }

  private func view(
    _ state: HiddenChatsUiState, selection: ConversationSelectionState = .init()
  ) -> HiddenChatsStateView {
    HiddenChatsStateView(
      state: state, selection: selection, onBack: { taps.append("back") },
      onSelectionExit: { taps.append("exit") }, onSelectAll: { taps.append("all") },
      onSelectionAction: { taps.append("action:\($0)") },
      onConversationClick: { taps.append("open:\($0)") },
      onConversationLongPress: { taps.append("select:\($0.id)") })
  }

  @Test("should show the title and the rows, and open a chat from its row")
  func titleAndRows() throws {
    let tree = try view(
      HiddenChatsUiState(
        conversations: [conversation("a", "Ana"), conversation("b", "Book club")],
        isLoading: false)
    ).inspect()

    _ = try tree.find(text: L10n.string(.hiddenChatsTitle))
    _ = try tree.find(text: "Ana")
    _ = try tree.find(text: "Book club")
    let rows = try tree.findAll(ChatItem.self)
    try rows[0].actualView().onTap()
    try rows[1].actualView().onLongPress?()

    #expect(rows.count == 2)
    #expect(taps.values == ["open:a", "select:b"])
  }

  @Test("should say there is nothing hidden when the list is empty, and not while it loads")
  func emptyAndLoading() throws {
    let empty = try view(HiddenChatsUiState(conversations: [], isLoading: false)).inspect()
    _ = try empty.find(text: L10n.string(.hiddenChatsEmpty))

    let loading = try view(HiddenChatsUiState(conversations: [], isLoading: true)).inspect()
    #expect(throws: (any Error).self) { try loading.find(text: L10n.string(.hiddenChatsEmpty)) }
    _ = try loading.find(ViewType.ProgressView.self)
  }

  @Test("should go back from the arrow of the header")
  func backArrow() throws {
    let tree = try view(HiddenChatsUiState(conversations: [], isLoading: false)).inspect()

    try tree.find(ViewType.Button.self).tap()

    #expect(taps.values == ["back"])
  }

  @Test("should swap the header for the selection's bars, with Unhide and not Hide")
  func selectionMode() throws {
    var selection = ConversationSelectionState()
    selection.selectedIds = ["a"]
    selection.actions = [.mute, .unhide, .delete]
    let tree = try view(
      HiddenChatsUiState(conversations: [conversation("a", "Ana")], isLoading: false),
      selection: selection
    ).inspect()

    #expect(throws: (any Error).self) { try tree.find(text: L10n.string(.hiddenChatsTitle)) }
    _ = try tree.find(text: L10n.string(.selectionCount, 1))
    try tree.find(button: L10n.string(.conversationActionUnhide)).tap()
    #expect(throws: (any Error).self) { try tree.find(button: L10n.string(.chatMenuActionHide)) }

    #expect(taps.values == ["action:unhide"])
  }

  @Test("should draw no selection bars for a selection made only from a sheet")
  func sheetSelectionIsNotSelecting() throws {
    var selection = ConversationSelectionState()
    selection.selectedIds = ["a"]
    selection.fromSheet = true
    let tree = try view(
      HiddenChatsUiState(conversations: [conversation("a", "Ana")], isLoading: false),
      selection: selection
    ).inspect()

    _ = try tree.find(text: L10n.string(.hiddenChatsTitle))
  }
}
