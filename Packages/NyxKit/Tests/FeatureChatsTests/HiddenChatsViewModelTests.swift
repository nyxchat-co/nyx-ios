import NyxDesignSystem
import NyxFoundation
import NyxTestSupport
import Testing

@testable import FeatureChats
@testable import NyxDomain

/// The hidden list: nyx-android's `HiddenChatsViewModelTest`. It follows the hidden conversations
/// only while `HiddenReveal` says the secret code revealed them, and closes itself the moment the
/// reveal ends.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct HiddenChatsViewModelTests {
  private let rig = SelectionTestRig()
  private let reveal = HiddenReveal()
  private let getHidden = StubNoParamsUseCase<AsyncThrowingStream<[Conversation], any Error>>(
    answer: { TestStreams.of([Conversation]()) })

  /// The hidden conversations stream `rows` from now on.
  private func given(_ rows: [Conversation]) {
    getHidden.stub(answer: { TestStreams.of(rows) })
  }

  private func makeViewModel() -> HiddenChatsViewModel {
    HiddenChatsViewModel(
      getHiddenConversations: getHidden, hiddenReveal: reveal,
      selection: rig.selection(inHiddenList: true))
  }

  private static func conversation(_ id: String, name: String = "Hidden") -> Conversation {
    Conversation(
      id: id, name: name, participants: [], lastMessage: nil, unreadCount: 0, isPinned: false,
      createdAt: 0, updatedAt: 0, type: .direct, status: .active,
      avatarUrl: nil, orgId: nil, isHidden: true)
  }

  @Test("should read no hidden conversation until the code revealed them")
  func nothingBeforeReveal() async {
    given([Self.conversation("h1")])
    let viewModel = makeViewModel()

    viewModel.onAppear()
    await advanceUntilIdle(viewModel, parkedJobs: 1)

    #expect(getHidden.callCount == 0)
    #expect(viewModel.state.conversations.isEmpty)
  }

  @Test("should list the hidden conversations once revealed, and stop loading")
  func listsWhenRevealed() async {
    given([Self.conversation("h1"), Self.conversation("h2")])
    reveal.reveal()
    let viewModel = makeViewModel()

    viewModel.onAppear()
    #expect(await waitUntil { viewModel.state.conversations.count == 2 })

    #expect(viewModel.state.conversations.map(\.id) == ["h1", "h2"])
    #expect(!viewModel.state.isLoading)
  }

  @Test("should close the screen and drop its rows when the reveal ends")
  func closesWhenConcealed() async {
    given([Self.conversation("h1")])
    reveal.reveal()
    let viewModel = makeViewModel()
    let log = HiddenChatsEventLog(viewModel)
    viewModel.onAppear()
    #expect(await waitUntil { viewModel.state.conversations.count == 1 })

    reveal.conceal()
    #expect(await waitUntil { viewModel.state.conversations.isEmpty })
    let state = viewModel.state

    #expect(!state.isLoading)
    #expect(await log.waitFor(count: 1))
    #expect(log.events == [.close])
  }

  @Test("should close the screen when the app locks, which conceals the list")
  func closesOnLock() async {
    given([Self.conversation("h1")])
    reveal.reveal()
    let viewModel = makeViewModel()
    let log = HiddenChatsEventLog(viewModel)
    viewModel.onAppear()
    #expect(await waitUntil { viewModel.state.conversations.count == 1 })

    reveal.onLocked()
    #expect(await waitUntil { viewModel.state.conversations.isEmpty })

    #expect(await log.waitFor(count: 1))
    #expect(log.events == [.close])
  }

  @Test("should conceal the list on Back, so the next time is the code again")
  func backConceals() {
    reveal.reveal()

    makeViewModel().onBackClicked()

    #expect(!reveal.isRevealed)
  }

  @Test("should open the chat on a tap, and toggle the row while the list is selecting")
  func tapOpensOrToggles() async {
    let first = Self.conversation("h1")
    given([first, Self.conversation("h2")])
    reveal.reveal()
    let viewModel = makeViewModel()
    let log = HiddenChatsEventLog(viewModel)
    viewModel.onAppear()
    #expect(await waitUntil { viewModel.state.conversations.count == 2 })

    viewModel.onConversationLongPressed(first)
    viewModel.onConversationClicked("h2")
    #expect(viewModel.selection.state.selectedIds == ["h1", "h2"])
    viewModel.onConversationClicked("h1")
    viewModel.onConversationClicked("h2")
    #expect(!viewModel.selection.state.isSelecting)
    viewModel.onConversationClicked("h1")

    #expect(await log.waitFor(count: 1))
    #expect(log.events == [.openChat(conversationId: "h1")])
  }

  @Test("should offer Unhide and not Hide, and write the reveal of the selected rows")
  func unhidesTheSelection() async {
    let first = Self.conversation("h1")
    given([first, Self.conversation("h2")])
    reveal.reveal()
    let viewModel = makeViewModel()
    viewModel.onAppear()
    #expect(await waitUntil { viewModel.state.conversations.count == 2 })

    viewModel.onConversationLongPressed(first)
    viewModel.onSelectAllClicked()
    #expect(viewModel.selection.state.actions.contains(.unhide))
    #expect(!viewModel.selection.state.actions.contains(.hide))
    viewModel.selection.onAction(.unhide)
    await viewModel.selection.idle()

    #expect(
      rig.messages.calls.contains(
        .setConversationsHidden(conversationIds: ["h1", "h2"], hidden: false)))
  }

  @Test("should leave selection mode when the reveal ends")
  func concealEndsSelection() async {
    let first = Self.conversation("h1")
    given([first])
    reveal.reveal()
    let viewModel = makeViewModel()
    viewModel.onAppear()
    #expect(await waitUntil { viewModel.state.conversations.count == 1 })
    viewModel.onConversationLongPressed(first)
    #expect(viewModel.selection.state.isSelecting)

    reveal.conceal()
    #expect(await waitUntil { viewModel.state.conversations.isEmpty })

    #expect(!viewModel.selection.state.isSelecting)
  }

  @Test("should drop a selected row that is unhidden from the selection as the list changes")
  func unhiddenRowLeavesSelection() async {
    let first = Self.conversation("h1")
    let second = Self.conversation("h2")
    let (stream, rows) = AsyncThrowingStream.makeStream(of: [Conversation].self)
    getHidden.stub(answer: { stream })
    reveal.reveal()
    let viewModel = makeViewModel()
    viewModel.onAppear()
    rows.yield([first, second])
    #expect(await waitUntil { viewModel.state.conversations.count == 2 })
    viewModel.onConversationLongPressed(first)
    viewModel.onConversationClicked("h2")

    rows.yield([second])
    #expect(await waitUntil { viewModel.state.conversations.count == 1 })

    #expect(viewModel.selection.state.selectedIds == ["h2"])
  }

  @Test("should end the spinner on an empty list when the hidden list fails to load")
  func failedLoad() async {
    getHidden.stub(answer: { TestStreams.failing(AppError.generalError()) })
    reveal.reveal()
    let viewModel = makeViewModel()

    viewModel.onAppear()
    #expect(await waitUntil { !viewModel.state.isLoading })

    #expect(viewModel.state.conversations.isEmpty)
  }

  @Test("should start once, however often the screen appears")
  func startsOnce() async {
    reveal.reveal()
    let viewModel = makeViewModel()

    viewModel.onAppear()
    viewModel.onAppear()
    #expect(await waitUntil { !viewModel.state.isLoading })

    #expect(getHidden.callCount == 1)
  }
}

/// Every event a hidden list sends, in order.
@MainActor
final class HiddenChatsEventLog {
  private(set) var events: [HiddenChatsEvent] = []

  init(_ viewModel: HiddenChatsViewModel) {
    let stream = viewModel.events
    Task { @MainActor in
      for await event in stream { self.events.append(event) }
    }
  }

  /// Waits until `count` events are in the log. The screen's job follows the reveal for as long as
  /// the view model lives, so the log does not end with the test.
  func waitFor(count: Int) async -> Bool {
    await waitUntil { events.count >= count }
  }
}
