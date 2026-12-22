import NyxDesignSystem
import NyxDomain
import NyxL10n
import NyxProtocol
import NyxTestSupport
import SwiftUI
import Testing
import ViewInspector

@testable import FeatureChat
@testable import NyxDesignSystem

// The pieces of the chat screen read through their view trees, which `ReplyUITests`,
// `SearchUITests` and `LinkUITests` read on the simulator: the reply bar and the swipe row, the
// search header and its position bar, and the link in a bubble and the composer's field. Each
// piece is built from the real `ChatViewModel`'s state over the fakes of `ChatFixture`, its
// handlers the view model's, so a tap reaches the view model as it does on the screen; no test
// boots the app. The whole `ChatScreen` needs the session, the camera and the system's pickers,
// which only a full app run provides. A full run is also where the swipe's finger on the running
// list, the Reply action of VoiceOver and the long press that opens the link's context menu are
// read: ViewInspector reads none of them. The copy itself is `SensitivePasteboardTests`'s.

/// The button of `tree` whose icon says `label`.
private func iconButton<V: BaseViewType>(
  in tree: InspectableView<V>, labelled label: String
) throws -> InspectableView<ViewType.Button> {
  try tree.find(
    ViewType.Button.self,
    where: { button in
      (try? button.labelView().find(
        NyxIconView.self, where: { try $0.actualView().label == label })) != nil
    })
}

// MARK: - Reply

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ReplyScreenTests {
  private let fixture = ChatFixture()
  private let original = Message(
    id: "orig", conversationId: ChatFixture.conversationId, senderId: ChatFixture.otherDid,
    content: "lunch?", timestamp: 1_000, status: .delivered, type: .text)

  private func viewModel() async -> ChatViewModel {
    fixture.stubMessages([original])
    return await fixture.directViewModel()
  }

  private func composer(_ viewModel: ChatViewModel) -> some View {
    ComposerHost(viewModel: viewModel)
  }

  @Test("should draw the quote and the author in the bar, with the X as its one control")
  func barShowsTheQuote() async throws {
    let viewModel = await viewModel()
    viewModel.startReply("orig")
    let reply = try #require(viewModel.state.replyingTo)

    let tree = try ReplyBar(
      replyTo: reply, author: replyAuthorOf(reply, state: viewModel.state), onCancel: {}
    ).inspect()

    _ = try tree.find(text: "lunch?")
    _ = try tree.find(text: replyAuthorOf(reply, state: viewModel.state))
    // The quote is not a button: only the X is
    #expect(tree.findAll(ViewType.Button.self).count == 1)
  }

  @Test("should drop the reply, keep the draft and send nothing when the X is tapped")
  func xDropsTheReply() async throws {
    let viewModel = await viewModel()
    viewModel.startReply("orig")
    viewModel.updateMessageInput("Noon")

    let host = ComposerHost(viewModel: viewModel)
    try iconButton(in: try host.inspect(), labelled: L10n.string(.chatReplyCancel)).tap()

    #expect(viewModel.state.replyingTo == nil)
    #expect(viewModel.state.messageInput == "Noon")
    #expect(fixture.sendMessage.calls.isEmpty)
    #expect(throws: (any Error).self) {
      try iconButton(in: try host.inspect(), labelled: L10n.string(.chatReplyCancel))
    }
  }

  @Test("should show the bar once a message is swiped, and take it away when the reply is sent")
  func barLivesUntilTheSend() async throws {
    let viewModel = await viewModel()
    let host = ComposerHost(viewModel: viewModel)
    #expect(throws: (any Error).self) {
      try iconButton(in: try host.inspect(), labelled: L10n.string(.chatReplyCancel))
    }

    viewModel.startReply("orig")
    _ = try iconButton(in: try host.inspect(), labelled: L10n.string(.chatReplyCancel))
    viewModel.updateMessageInput("Noon is good")
    try host.inspect().find(viewWithAccessibilityIdentifier: NyxTestTags.sendMessageFab)
      .button().tap()
    #expect(await advanceUntilIdle(viewModel))

    #expect(fixture.sendMessage.calls.first?.replyTo?.id == "orig")
    #expect(throws: (any Error).self) {
      try iconButton(in: try host.inspect(), labelled: L10n.string(.chatReplyCancel))
    }
  }

  @Test("should give the whole row the touch, not only the bubble")
  func rowTakesTheTouch() throws {
    let row = Text("short").swipeToReply(
      SwipeToReplyConfiguration(enabled: true, onReply: {}))

    let shape = try row.inspect().find(text: "short").contentShape(Rectangle.self)

    #expect(shape.eoFill == false)
  }
}

// MARK: - Search

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct SearchScreenTests {
  private let fixture = ChatFixture()
  private let clock = TestClock()

  init() {
    fixture.clock = clock
  }

  private func message(_ id: String, _ content: String, _ timestamp: Int64) -> Message {
    Message(
      id: id, conversationId: ChatFixture.conversationId, senderId: ChatFixture.otherDid,
      content: content, timestamp: timestamp, status: .delivered, type: .text)
  }

  /// A conversation of a message of the peer's and one of ours that both say "lunch", with the
  /// search open.
  private func searching() async -> ChatViewModel {
    let messages = [
      message("peer", "Lunch at noon?", 1_000), message("own", "Lunch is on me", 2_000),
    ]
    fixture.stubMessages(messages)
    fixture.stubSearchable { messages }
    let viewModel = await fixture.loadedViewModel()
    viewModel.onSearchStarted()
    return viewModel
  }

  private func header(_ viewModel: ChatViewModel) -> ChatSearchHeader {
    ChatSearchHeader(viewModel: viewModel)
  }

  private func bar(_ viewModel: ChatViewModel) -> ChatSearchNavigationBar {
    ChatSearchNavigationBar(viewModel: viewModel)
  }

  @Test("should type a query as it is, without a capital, into the view model")
  func queryIsNotCapitalised() async throws {
    let viewModel = await searching()
    let field = try header(viewModel).inspect().find(ViewType.TextField.self)

    #expect(try field.autocapitalization() == .none)
    try field.setInput("lunch")

    #expect(viewModel.state.searchQuery == "lunch")
    #expect(try header(viewModel).inspect().find(ViewType.TextField.self).input() == "lunch")
  }

  @Test("should count the matches from the newest, step to the older one and back")
  func positionStepsThroughTheMatches() async throws {
    let viewModel = await searching()
    viewModel.onSearchQueryChanged("lunch")
    #expect(await advanceUntilIdle(viewModel, clock: clock))

    let first = try bar(viewModel).inspect()
    _ = try first.find(text: L10n.string(.chatSearchPosition, 1, 2))
    #expect(try !iconButton(in: first, labelled: L10n.string(.chatSearchPrevious)).isDisabled())
    #expect(try iconButton(in: first, labelled: L10n.string(.chatSearchNext)).isDisabled())

    try iconButton(in: first, labelled: L10n.string(.chatSearchPrevious)).tap()

    let second = try bar(viewModel).inspect()
    _ = try second.find(text: L10n.string(.chatSearchPosition, 2, 2))
    #expect(throws: (any Error).self) {
      try second.find(text: L10n.string(.chatSearchPosition, 1, 2))
    }
    #expect(try iconButton(in: second, labelled: L10n.string(.chatSearchPrevious)).isDisabled())
    #expect(try !iconButton(in: second, labelled: L10n.string(.chatSearchNext)).isDisabled())
  }

  @Test("should say No results for a query nothing matches, and clear it with the X")
  func noResultsAndClear() async throws {
    let viewModel = await searching()
    viewModel.onSearchQueryChanged("zzz")
    #expect(await advanceUntilIdle(viewModel, clock: clock))

    _ = try bar(viewModel).inspect().find(text: L10n.string(.chatSearchNoResults))
    try iconButton(in: header(viewModel).inspect(), labelled: L10n.string(.chatSearchClear)).tap()

    #expect(viewModel.state.searchQuery.isEmpty)
    #expect(await advanceUntilIdle(viewModel, clock: clock))
    #expect(throws: (any Error).self) {
      try bar(viewModel).inspect().find(text: L10n.string(.chatSearchNoResults))
    }
    // With nothing typed there is nothing to clear
    #expect(throws: (any Error).self) {
      try iconButton(in: header(viewModel).inspect(), labelled: L10n.string(.chatSearchClear))
    }
  }

  @Test("should leave the search with the arrow, which brings the header and composer back")
  func closeLeavesTheSearch() async throws {
    let viewModel = await searching()
    #expect(viewModel.state.isSearching)

    try iconButton(in: header(viewModel).inspect(), labelled: L10n.string(.chatSearchClose)).tap()

    #expect(!viewModel.state.isSearching)
  }
}

// MARK: - Link

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct LinkScreenTests {
  private static let address = "example.org"
  private static let sentence = "go to \(address) today"

  private let fixture = ChatFixture()

  private func ownRow(
    _ text: String, onLinkClick: @escaping (String) -> Void = { _ in }
  ) -> OwnMessageRow {
    OwnMessageRow(
      content: text, time: "12:00", status: .sent, startsRun: true, onLinkClick: onLinkClick)
  }

  /// The text view of a bubble that carries links.
  private func linkedText(_ row: some View) throws -> InspectableView<ViewType.Text> {
    try row.inspect().find(ViewType.Text.self, where: { (try? $0.attributedString()) != nil })
  }

  /// The text of a bubble as it is drawn, with the link runs it carries.
  private func drawn(_ row: some View) throws -> AttributedString {
    try linkedText(row).attributedString()
  }

  @Test("should tag the address alone as the link, so a finger on the rest of the text opens none")
  func onlyTheAddressIsTheLink() throws {
    let text = try drawn(ownRow(Self.sentence))

    let linked = text.runs.filter { $0.link != nil }
    #expect(linked.count == 1)
    let run = try #require(linked.first)
    #expect(String(text[run.range].characters) == Self.address)
    #expect(run.underlineStyle == .single)
    #expect(run.link.flatMap(LinkTag.index(of:)) == 0)
  }

  @Test("should open the address of the link that is tapped, through the row's own handler")
  func tapOpensTheAddress() throws {
    let opened = Recorder<String>()
    let row = ownRow(Self.sentence, onLinkClick: { opened.append($0) })
    let url = try #require(try drawn(row).runs.compactMap(\.link).first)

    let openURL = try linkedText(row).environment(\.openURL)
    openURL(url)

    #expect(opened.values == ["https://\(Self.address)"])
    // A URL the row did not make is no link of the text
    #expect(
      LinkTag.address(
        of: URL(string: "https://elsewhere.test")!, in: LinkDetector.links(Self.sentence))
        == nil)
  }

  @Test("should carry no link in a message with no address, as the peer's seeded one")
  func noAddressNoLink() throws {
    let tree = try ownRow("Lunch at noon?").inspect()

    _ = try tree.find(text: "Lunch at noon?")
    #expect(throws: (any Error).self) {
      try tree.find(ViewType.Text.self, where: { (try? $0.attributedString()) != nil })
    }
  }

  @Test("should show what is typed in the composer's field and offer Send once there is text")
  func composerHoldsTheTypedText() async throws {
    let viewModel = await fixture.directViewModel()
    let host = ComposerHost(viewModel: viewModel)
    #expect(
      throws: (any Error).self,
      performing: {
        try host.inspect().find(viewWithAccessibilityIdentifier: NyxTestTags.sendMessageFab)
      })

    var field = try host.inspect().find(ComposerTextView.self).actualView()
    field.text = Self.sentence

    #expect(viewModel.state.messageInput == Self.sentence)
    #expect(try host.inspect().find(ComposerTextView.self).actualView().text == Self.sentence)
    #expect(
      try !host.inspect().find(viewWithAccessibilityIdentifier: NyxTestTags.sendMessageFab)
        .button().isDisabled())
  }
}

// MARK: - Shared in

/// What "Share to" hands the chat: the text lands in the composer's field, which the UI test of
/// `ShareToNyxUITests` found by its value.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct SharedInComposerTests {
  private let fixture = ChatFixture()

  @Test("should put the shared line in the composer's field, ready to send")
  func sharedTextLandsInTheField() async throws {
    let viewModel = await fixture.directViewModel()

    viewModel.onSharedIn(SharedContent(text: "Shared from a UI test"))
    #expect(await advanceUntilIdle(viewModel))

    let host = ComposerHost(viewModel: viewModel)
    #expect(
      try host.inspect().find(ComposerTextView.self).actualView().text == "Shared from a UI test")
    _ = try host.inspect().find(viewWithAccessibilityIdentifier: NyxTestTags.sendMessageFab)
  }
}

@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ComposerScheduleGestureTests {
  private let fixture = ChatFixture()

  @Test("should open the time sheet from a held Send only where the draft can be scheduled")
  func heldSendSchedulesWhereOffered() async throws {
    fixture.messageRepository.stub {
      $0.getConversationById = { _ in ChatFixture.didConversation() }
    }
    let viewModel = await fixture.directViewModel()
    viewModel.updateMessageInput("see you")
    let host = ComposerHost(viewModel: viewModel)

    try host.inspect().find(viewWithAccessibilityIdentifier: NyxTestTags.sendMessageFab)
      .callOnLongPressGesture()

    #expect(viewModel.state.scheduleSheet == .draft)
  }

  @Test("should leave a held Send without a long press where scheduling is not offered")
  func heldSendHasNoGestureInAWhistle() async throws {
    let viewModel = await fixture.whistleViewModel()
    viewModel.updateMessageInput("a tip")
    let host = ComposerHost(viewModel: viewModel)

    #expect(throws: (any Error).self) {
      try host.inspect().find(viewWithAccessibilityIdentifier: NyxTestTags.sendMessageFab)
        .callOnLongPressGesture()
    }
  }
}

/// The reply bar's host: the composer over a view model's state, with the focus its field takes.
@MainActor
struct ComposerHost: View {
  let viewModel: ChatViewModel
  @FocusState private var isFocused: Bool

  var body: some View {
    ChatComposer(
      viewModel: viewModel, isFocused: $isFocused,
      actions: ChatComposerActions(
        viewModel: viewModel, microphoneGate: MicrophoneGate(permission: nil),
        onSettingsUnavailable: {}),
      microphoneRefusal: nil)
  }
}
