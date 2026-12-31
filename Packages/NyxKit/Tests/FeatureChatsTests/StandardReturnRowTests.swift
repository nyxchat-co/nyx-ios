import NyxDesignSystem
import NyxDomain
import NyxL10n
import NyxTestSupport
import SwiftUI
import Testing
import ViewInspector

@testable import FeatureChats

/// The way back from Standard on the chat list: when the row is drawn, and what its tap does.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct StandardReturnRowTests {
  private let taps = Recorder<String>()

  private func list(
    searching: Bool = false, selected: Set<String> = [], offered: Bool = true
  ) -> ChatsStateView {
    var state = ChatsUiState(isLoadingUser: false)
    state.isSearchActive = searching
    var selection = ConversationSelectionState()
    selection.selectedIds = selected
    return ChatsStateView(
      state: state, selection: selection, bottomContentPadding: 0, actions: ChatsActions(),
      onReturnFromStandard: offered ? { [taps] in taps.append("back") } : nil,
      onReturnRowDrawn: { [taps] in taps.append("drawn") })
  }

  @Test("the list draws the row while the way back is offered, and a tap takes it")
  func row() throws {
    let row = try list().inspect().find(StandardReturnRow.self)

    // The words are inside the button, so a tap anywhere on the line takes it
    let button = try row.find(ViewType.Button.self)
    _ = try button.find(text: L10n.string(.torOfferReturnRow))
    try button.tap()

    #expect(taps.values == ["back"])
  }

  @Test("the list says when it drew the row, and only then")
  func drawn() throws {
    let row = try list().inspect().find(StandardReturnRow.self)
    #expect(taps.values == [])

    try row.find(ViewType.Button.self).callOnAppear()

    #expect(taps.values == ["drawn"])
  }

  @Test("no row without the offer of a way back, while searching or while selecting")
  func noRow() throws {
    let lists = [list(offered: false), list(searching: true), list(selected: ["a"])]
    for list in lists {
      #expect(throws: (any Error).self) { try list.inspect().find(StandardReturnRow.self) }
    }
  }

  @Test("a tap goes back once while the change runs, and says what it did not do")
  func model() async {
    let goes = Recorder<String>()
    let reports = Recorder<L10nKey>()
    let (shown, continuation) = AsyncStream.makeStream(of: Bool.self)
    let model = StandardReturnViewModel(
      observeShown: { shown }, drawn: {},
      goBack: {
        await MainActor.run { goes.append("back") }
        return .notChanged
      },
      report: { reports.append($0) })
    let observing = Task { await model.observe() }
    defer { observing.cancel() }
    continuation.yield(true)
    #expect(await waitUntil { model.isShown })

    model.onGoBack()
    model.onGoBack()

    #expect(await waitUntil { !reports.values.isEmpty })
    #expect(goes.values == ["back"])
    #expect(reports.values == [.torForAllNotChanged])
  }
}
