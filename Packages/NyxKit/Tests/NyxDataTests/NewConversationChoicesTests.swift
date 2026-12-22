import FeatureChats
import FeatureWhistles
import NyxDesignSystem
import NyxDomain
import NyxTestSupport
import Testing

/// The four choices of the new-conversation sheet, through the real `ChatsViewModel` and
/// `WhistlesViewModel`: both tabs open the same sheet, so a choice leads to the same place from
/// either.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct NewConversationChoicesTests {
  enum Tab: CaseIterable {
    case chats, whistles
  }

  enum Choice: CaseIterable {
    case newChat, newGroup, newWhistle, noteToSelf

    var route: NewConversationRoute {
      switch self {
      case .newChat: .newContact
      case .newGroup: .newGroup
      case .newWhistle: .newWhistle
      case .noteToSelf: .noteToSelf(conversationId: NewConversationRig.noteId)
      }
    }
  }

  @Test(
    "every choice routes the same from the Chats tab and the Whistles tab, and closes the sheet",
    arguments: Tab.allCases, Choice.allCases)
  func choicesRouteAlike(tab: Tab, choice: Choice) async {
    let rig = NewConversationRig(tab, noteAnswered: true)

    rig.openSheet()
    rig.pick(choice)

    #expect(await waitUntil { rig.routes.count == 1 })
    #expect(rig.routes == [choice.route])
    #expect(!rig.isSheetOpen)
  }

  @Test(
    "a second tap on the note to self while the first is still answered opens it once",
    arguments: Tab.allCases)
  func noteToSelfOpensOnce(tab: Tab) async {
    let rig = NewConversationRig(tab, noteAnswered: false)

    rig.openSheet()
    rig.pick(.noteToSelf)
    rig.openSheet()
    rig.pick(.noteToSelf)
    rig.noteGate.open()

    #expect(await waitUntil { rig.routes.count == 1 })
    #expect(rig.routes == [Choice.noteToSelf.route])
    #expect(rig.messages.calls.filter { $0 == .getOrCreateNoteToSelf }.count == 1)
  }

  @Test(
    "a hidden note to self from the chooser opens only for the right code, on both tabs",
    arguments: Tab.allCases, [SelectionTestRig.code, SelectionTestRig.wrongCode, nil])
  func hiddenNoteAsksTheCode(tab: Tab, answer: String?) async {
    let rig = NewConversationRig(tab, noteAnswered: true, noteIsHidden: true, isCodeSet: true)

    rig.openSheet()
    rig.pick(.noteToSelf)
    #expect(await waitUntil { rig.selection.state.awaitingCode })
    #expect(rig.routes.isEmpty)

    if let answer {
      rig.selection.onCode(answer)
    } else {
      rig.selection.onCodeDismissed()
    }
    await rig.selection.idle()

    #expect(!rig.selection.state.awaitingCode)
    if answer == SelectionTestRig.code {
      #expect(await waitUntil { rig.routes.count == 1 })
      #expect(rig.routes == [Choice.noteToSelf.route])
    } else {
      #expect(rig.routes.isEmpty)
    }
  }

  @Test(
    "a hidden note to self with no code on this install asks the PIN and a new code, then opens",
    arguments: Tab.allCases)
  func hiddenNoteWithoutCodeSetsOne(tab: Tab) async {
    let rig = NewConversationRig(tab, noteAnswered: true, noteIsHidden: true, isCodeSet: false)

    rig.openSheet()
    rig.pick(.noteToSelf)
    #expect(await PinStepUpTesting.pass(rig.selection.stepUp))
    #expect(await PinStepUpTesting.wait(until: { rig.selection.state.awaitingNewCode }))
    #expect(!rig.selection.state.awaitingCode)
    #expect(rig.routes.isEmpty)

    rig.selection.onNewCode("4829", repeat: "4829")

    #expect(await waitUntil { rig.routes.count == 1 })
    #expect(rig.routes == [Choice.noteToSelf.route])
  }
}

/// What both view models offer of the sheet.
@MainActor
protocol NewConversationSheetOwner: AnyObject {
  var showsNewChatChooser: Bool { get }
  func onStartNewChat()
  func onNewDirectChatSelected()
  func onNewGroupSelected()
  func onNewWhistleSelected()
  func onNewNoteToSelfSelected()
}

extension ChatsViewModel: NewConversationSheetOwner {
  var showsNewChatChooser: Bool { state.showNewChatChooser }
}

extension WhistlesViewModel: NewConversationSheetOwner {
  var showsNewChatChooser: Bool { state.showNewChatChooser }
}

/// A tab's view model over stubs, and the routes it sent. The note's conversation is answered once
/// `noteGate` opens, or at once; it is hidden when `noteIsHidden`, and `isCodeSet` is what the
/// selection finds of the secret code.
@MainActor
final class NewConversationRig {
  nonisolated static let noteId = "note-1"

  let noteGate = TestGate()
  let messages = FakeMessageRepository()
  let selection: ConversationSelection
  private let sheet: any NewConversationSheetOwner
  private let sent = SentRoutes()

  var routes: [NewConversationRoute] { sent.routes }
  var isSheetOpen: Bool { sheet.showsNewChatChooser }

  init(
    _ tab: NewConversationChoicesTests.Tab, noteAnswered: Bool, noteIsHidden: Bool = false,
    isCodeSet: Bool = true
  ) {
    let gate = noteGate
    messages.stub {
      $0.getOrCreateNoteToSelf = {
        try await gate.wait()
        var note = Conversation.noteToSelf(id: Self.noteId)
        note.isHidden = noteIsHidden
        return note
      }
    }
    if noteAnswered { gate.open() }
    let selectionRig = SelectionTestRig()
    selectionRig.isHiddenCodeSet.stub(isCodeSet)
    let selection = selectionRig.selection()
    self.selection = selection
    let openNote = OpenNoteToSelfUseCase(messageRepository: messages)
    switch tab {
    case .chats:
      let viewModel = Self.chats(openNote, selection)
      sent.collect(viewModel.events) {
        if case .newConversation(let route) = $0 { route } else { nil }
      }
      sheet = viewModel
    case .whistles:
      let viewModel = WhistlesViewModel(
        getConversationsUseCase: StubNoParamsUseCase<
          AsyncThrowingStream<[Conversation], any Error>
        >(answer: { TestStreams.of([Conversation]()) }),
        openNoteToSelfUseCase: openNote, selection: selection)
      sent.collect(viewModel.events) {
        if case .newConversation(let route) = $0 { route } else { nil }
      }
      sheet = viewModel
    }
  }

  func openSheet() {
    sheet.onStartNewChat()
  }

  func pick(_ choice: NewConversationChoicesTests.Choice) {
    switch choice {
    case .newChat: sheet.onNewDirectChatSelected()
    case .newGroup: sheet.onNewGroupSelected()
    case .newWhistle: sheet.onNewWhistleSelected()
    case .noteToSelf: sheet.onNewNoteToSelfSelected()
    }
  }

  private static func chats(
    _ openNote: OpenNoteToSelfUseCase, _ selection: ConversationSelection
  ) -> ChatsViewModel {
    let filter = FilterConversationsUseCase()
    return ChatsViewModel(
      getUserProfileUseCase: StubNoParamsUseCase(GetUserProfileUseCase.Result.noUser),
      getConversationsUseCase: StubNoParamsUseCase<
        AsyncThrowingStream<[Conversation], any Error>
      >(answer: { TestStreams.of([Conversation]()) }),
      filterConversationsUseCase: filter,
      searchConversationsUseCase: SearchConversationsUseCase(filterConversationsUseCase: filter),
      getRecentContactsUseCase: StubNoParamsUseCase<
        AsyncThrowingStream<[RecentContact], any Error>
      >(answer: { TestStreams.of([RecentContact]()) }),
      searchPeopleUseCase: StubUseCase<
        SearchPeopleUseCase.Params, AsyncThrowingStream<[RecentContact], any Error>
      >(answer: { _ in TestStreams.of([RecentContact]()) }),
      searchMessagesUseCase: StubUseCase<
        SearchMessagesUseCase.Params, AsyncThrowingStream<[MessageSearchResult], any Error>
      >(answer: { _ in TestStreams.of([MessageSearchResult]()) }),
      matchHiddenCodeUseCase: StubUseCase<String, Bool>(false),
      openNoteToSelfUseCase: openNote,
      hiddenReveal: HiddenReveal(),
      selection: selection,
      getConversationForContactUseCase: StubUseCase<String, Conversation?>(nil),
      getLeftGroupMemberNamesUseCase: StubNoParamsUseCase<
        AsyncThrowingStream<[String: [String: String]], any Error>
      >(answer: { TestStreams.of([String: [String: String]]()) }),
      getGroupsWeWereRemovedFromUseCase: StubNoParamsUseCase<
        AsyncThrowingStream<Set<String>, any Error>
      >(answer: { TestStreams.of(Set<String>()) }))
  }
}

/// The routes a view model has sent.
@MainActor
final class SentRoutes {
  private(set) var routes: [NewConversationRoute] = []

  func collect<Event: Sendable>(
    _ events: AsyncStream<Event>, route: @escaping @Sendable (Event) -> NewConversationRoute?
  ) {
    Task {
      for await event in events {
        if let route = route(event) { routes.append(route) }
      }
    }
  }
}
