import NyxDesignSystem
import NyxFoundation
import NyxTestSupport
import Testing

@testable import FeatureChats
@testable import NyxDomain

/// What the chat-list search does with the secret code: nyx-android's `ChatsViewModelSearchTest`,
/// the hidden code cases. The debounced query is asked of `MatchHiddenCodeUseCase` for every
/// non-blank query, and a right answer is the one "Hidden chats" row, which lasts until the query is
/// edited; tapping the row reveals the hidden list, closes the search and opens the list.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ChatsViewModelHiddenTests {
  private let fixture = ChatsFixture()

  /// A view model with the search open and `query` typed and settled.
  private func searching(_ query: String) async -> ChatsViewModel {
    let viewModel = await fixture.loadedViewModel()
    viewModel.onSearchActivated()
    viewModel.onSearchQueryChanged(query)
    await runCurrent(viewModel, clock: fixture.clock)
    fixture.clock.advance(by: .milliseconds(300))
    await advanceUntilIdle(viewModel, clock: fixture.clock)
    return viewModel
  }

  @Test("should show the hidden chats' row when the query settles on the secret code")
  func rightCodeShowsRow() async {
    // Given
    fixture.matchHiddenCode.stub(answer: { $0 == "4829" })

    // When
    let viewModel = await searching("4829")

    // Then
    #expect(viewModel.state.showHiddenChatsRow)
    #expect(fixture.matchHiddenCode.calls == ["4829"])
  }

  @Test("should show no row for a wrong code, and search for it like any other query")
  func wrongCodeShowsNothing() async {
    // Given
    fixture.matchHiddenCode.stub(answer: { $0 == "4829" })

    // When
    let viewModel = await searching("4830")

    // Then
    #expect(!viewModel.state.showHiddenChatsRow)
    #expect(fixture.searchPeople.calls == [.init(query: "4830")])
  }

  @Test("should ask for every non-blank query, whatever its shape, and never for a blank one")
  func asksForEveryNonBlankQuery() async {
    // Given
    let viewModel = await fixture.loadedViewModel()
    viewModel.onSearchActivated()

    // When a long word, a single digit, a code with a space around it and blanks settle
    for query in ["alice", "7", " 4829 ", "   ", ""] {
      viewModel.onSearchQueryChanged(query)
      await runCurrent(viewModel, clock: fixture.clock)
      fixture.clock.advance(by: .milliseconds(300))
      await advanceUntilIdle(viewModel, clock: fixture.clock)
    }

    // Then the candidates are trimmed, and a blank one is never asked
    #expect(fixture.matchHiddenCode.calls == ["alice", "7", "4829"])
  }

  @Test("should show no row while the search is closed, whatever the query was")
  func closedSearchShowsNothing() async {
    // Given the code is typed
    fixture.matchHiddenCode.stub(true)
    let viewModel = await searching("4829")
    #expect(viewModel.state.showHiddenChatsRow)

    // When the search is left
    viewModel.onSearchDeactivated()
    await advanceUntilIdle(viewModel, clock: fixture.clock)

    // Then
    #expect(!viewModel.state.showHiddenChatsRow)
    #expect(viewModel.state.searchQuery == "")
  }

  @Test("should drop the row at once on an edit, and ask again when the query settles again")
  func editDropsRow() async {
    // Given the code is typed and its row shows
    fixture.matchHiddenCode.stub(true)
    let viewModel = await searching("4829")
    #expect(viewModel.state.showHiddenChatsRow)

    // When the query is edited
    viewModel.onSearchQueryChanged("48291")

    // Then the row goes before the new query settles
    #expect(!viewModel.state.showHiddenChatsRow)

    // When the edit is undone and the same query settles again
    viewModel.onSearchQueryChanged("4829")
    await runCurrent(viewModel, clock: fixture.clock)
    fixture.clock.advance(by: .milliseconds(300))
    await advanceUntilIdle(viewModel, clock: fixture.clock)

    // Then it is answered again, and the row is back
    #expect(viewModel.state.showHiddenChatsRow)
    #expect(fixture.matchHiddenCode.calls == ["4829", "4829"])
  }

  @Test("should drop an answer that comes after the query was edited")
  func lateAnswerIsDropped() async {
    // Given the check of the code waits for a gate
    let gate = AnswerGate()
    fixture.matchHiddenCode.stub(answer: { $0 == "4829" ? await gate.wait() : false })
    let viewModel = await fixture.loadedViewModel()
    viewModel.onSearchActivated()
    viewModel.onSearchQueryChanged("4829")
    await runCurrent(viewModel, clock: fixture.clock)
    fixture.clock.advance(by: .milliseconds(300))
    await waitUntil { !fixture.matchHiddenCode.calls.isEmpty }

    // When the query is edited and then the answer arrives
    viewModel.onSearchQueryChanged("48")
    gate.open(true)
    await advanceUntilIdle(viewModel, clock: fixture.clock)

    // Then the row does not show for the query that is on screen now
    #expect(!viewModel.state.showHiddenChatsRow)
  }

  @Test("should reveal the hidden list, close the search and open it when the row is tapped")
  func rowTapped() async {
    // Given
    fixture.matchHiddenCode.stub(true)
    var viewModel: ChatsViewModel? = await searching("4829")
    let log = ChatsEventLog(viewModel!)

    // When
    viewModel!.onHiddenChatsRowClicked()
    await advanceUntilIdle(viewModel!, clock: fixture.clock)

    // Then
    #expect(fixture.hiddenReveal.isRevealed)
    #expect(!viewModel!.state.isSearchActive)
    #expect(viewModel!.state.searchQuery == "")
    #expect(!viewModel!.state.showHiddenChatsRow)
    viewModel = nil
    #expect(await log.waitForEnd())
    #expect(log.events == [.openHiddenChats])
  }

  @Test("should conceal the hidden list when the chat list is shown again")
  func chatListShownConceals() async {
    // Given
    fixture.hiddenReveal.reveal()
    let viewModel = await fixture.loadedViewModel()

    // When
    viewModel.onChatListShown()

    // Then
    #expect(!fixture.hiddenReveal.isRevealed)
  }
}

/// Holds an answer until a test lets it go.
final class AnswerGate: Sendable {
  private let stream: AsyncStream<Bool>
  private let continuation: AsyncStream<Bool>.Continuation

  init() {
    (stream, continuation) = AsyncStream.makeStream(of: Bool.self)
  }

  func wait() async -> Bool {
    for await answer in stream { return answer }
    return false
  }

  func open(_ answer: Bool) {
    continuation.yield(answer)
  }
}
