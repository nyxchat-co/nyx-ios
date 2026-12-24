import NyxTestSupport
import Testing

@testable import FeatureContacts
@testable import NyxDomain

/// The use cases a `NewContactViewModel` takes, stubbed as nyx-android's test stubs its mocks:
/// no contacts and no selection unless a test says otherwise.
@MainActor
struct NewContactFixture {
  let getAllContactsGrouped = StubUseCase<Void, [ContactGroup]>([])
  let toggleContactSelection = StubUseCase<String, Contact>(
    Contact(id: "1", displayName: "Alex", avatarUrl: nil))
  let getSelectedContacts = StubNoParamsUseCase<[Contact]>([])
  let startChatWithSelectedContacts = StubNoParamsUseCase("conv")
  let errorHandler = RecordingErrorHandler()

  /// A view model over the stubs, not yet on screen.
  func makeViewModel() -> NewContactViewModel {
    NewContactViewModel(
      getAllContactsGroupedUseCase: getAllContactsGrouped,
      toggleContactSelectionUseCase: toggleContactSelection,
      getSelectedContactsUseCase: getSelectedContacts,
      startChatWithSelectedContactsUseCase: startChatWithSelectedContacts,
      globalErrorHandler: errorHandler
    )
  }

  /// A view model whose screen has appeared and loaded: Android's `createViewModel()` and
  /// `advanceUntilIdle()`, as Android loads in `init`.
  func loadedViewModel() async -> NewContactViewModel {
    let viewModel = makeViewModel()
    viewModel.onAppear()
    await advanceUntilIdle(viewModel)
    return viewModel
  }
}

/// Every event a view model sends from the moment the log is made.
@MainActor
final class NewContactEventLog {
  private(set) var events: [NewContactEvent] = []

  init(_ viewModel: NewContactViewModel) {
    let stream = viewModel.events
    Task { @MainActor in
      for await event in stream {
        self.events.append(event)
      }
    }
  }

  /// Waits until `count` events are in the log.
  func waitFor(count: Int) async -> Bool {
    await waitUntil { events.count >= count }
  }
}

/// The New Contact screen: nyx-android's `NewContactViewModelTest`, case for case, with the same
/// names. Where Android leaves the navigation of Start unverified, this checks the event that asks
/// the screen to open the chat. The cases after Android's pin what the port adds: the load at the
/// first appearance only, the loading state set before the job runs, the banner of a failed load,
/// toggle or start, and the quiet end of a cancelled one.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct NewContactViewModelTests {
  private let fixture = NewContactFixture()

  @Test("initial state loads contacts successfully")
  func initialStateLoadsContacts() async {
    // Given successful data loading
    let contactGroups = [
      ContactGroup(letter: "A", contacts: [Contact(id: "1", displayName: "Alex", avatarUrl: nil)])
    ]
    fixture.getAllContactsGrouped.stub(contactGroups)
    fixture.getSelectedContacts.stub([])

    // When the view model is created
    let viewModel = await fixture.loadedViewModel()

    // Then the initial state is correct
    let state = viewModel.state
    #expect(!state.isLoading)
    #expect(state.currentFilter == .contacts)
    #expect(state.contactGroups == contactGroups)
    #expect(state.selectedContacts.isEmpty)
    #expect(!state.hasSelectedContacts)
  }

  @Test("a load with no contacts moves to the Scan tab and hides Contacts")
  func noContactsShowsScan() async {
    let viewModel = await fixture.loadedViewModel()

    #expect(viewModel.state.currentFilter == .scanCode)
    #expect(!viewModel.state.showsContactsTab)
  }

  @Test("onFilterSelected updates current filter")
  func onFilterSelectedUpdatesFilter() async {
    let viewModel = await fixture.loadedViewModel()

    viewModel.onFilterSelected(.scanCode)

    #expect(viewModel.state.currentFilter == .scanCode)
  }

  @Test("onContactClicked toggles contact selection")
  func onContactClickedTogglesSelection() async {
    // Given a view model with contacts
    fixture.getAllContactsGrouped.stub([
      ContactGroup(
        letter: "A",
        contacts: [Contact(id: "1", displayName: "Alex", avatarUrl: nil, isSelected: false)])
    ])
    fixture.getSelectedContacts.stub([])
    let viewModel = await fixture.loadedViewModel()

    let selectedContact = Contact(id: "1", displayName: "Alex", avatarUrl: nil, isSelected: true)
    let selectedContacts = [selectedContact]
    fixture.toggleContactSelection.stub(selectedContact)
    fixture.getAllContactsGrouped.stub([ContactGroup(letter: "A", contacts: [selectedContact])])
    fixture.getSelectedContacts.stub(selectedContacts)

    // When the contact is clicked
    viewModel.onContactClicked("1")
    await advanceUntilIdle(viewModel)

    // Then the contact is toggled and the state updated
    #expect(fixture.toggleContactSelection.calls == ["1"])
    #expect(viewModel.state.hasSelectedContacts)
    #expect(viewModel.state.selectedContacts == selectedContacts)
    #expect(
      viewModel.state.contactGroups == [ContactGroup(letter: "A", contacts: [selectedContact])])
  }

  @Test("onStartChatClicked navigates to chat with selected contacts")
  func onStartChatClickedNavigatesToChat() async {
    let viewModel = await fixture.loadedViewModel()
    let log = NewContactEventLog(viewModel)
    fixture.startChatWithSelectedContacts.stub("conv_1_2")

    viewModel.onStartChatClicked()
    await advanceUntilIdle(viewModel)

    #expect(fixture.startChatWithSelectedContacts.callCount == 1)
    #expect(await log.waitFor(count: 1))
    #expect(log.events == [.openChat(conversationId: "conv_1_2")])
  }

  @Test("contact loading failure shows error state")
  func contactLoadingFailureShowsError() async {
    // Given a failing use case
    fixture.getAllContactsGrouped.stub(throwing: KotlinException("Network error"))
    fixture.getSelectedContacts.stub([])

    // When the view model is created
    let viewModel = await fixture.loadedViewModel()

    // Then the error state shows
    let state = viewModel.state
    #expect(!state.isLoading)
    #expect(state.error == "Network error")
    #expect(state.contactGroups.isEmpty)
  }

  // MARK: The port's own cases

  @Test("the contacts load at the first appearance only")
  func loadsAtFirstAppearanceOnly() async {
    let viewModel = fixture.makeViewModel()
    #expect(fixture.getAllContactsGrouped.calls.isEmpty)

    viewModel.onAppear()
    await advanceUntilIdle(viewModel)
    viewModel.onAppear()
    await advanceUntilIdle(viewModel)

    #expect(fixture.getAllContactsGrouped.calls.count == 1)
    #expect(fixture.getSelectedContacts.callCount == 1)
  }

  @Test("the load shows loading before its job runs, and clears an earlier error")
  func loadingIsSetBeforeTheJob() async {
    let viewModel = fixture.makeViewModel()

    viewModel.onAppear()

    #expect(viewModel.state.isLoading)
    #expect(viewModel.state.error == nil)
    await advanceUntilIdle(viewModel)
    #expect(!viewModel.state.isLoading)
  }

  @Test("a failed load raises no banner")
  func failedLoadRaisesNoBanner() async {
    fixture.getAllContactsGrouped.stub(throwing: KotlinException("Network error"))

    let viewModel = await fixture.loadedViewModel()

    #expect(viewModel.state.error == "Network error")
    #expect(fixture.errorHandler.errors.isEmpty)
  }

  @Test("a failed toggle keeps the contacts and the selection")
  func failedToggleKeepsState() async {
    let contactGroups = [
      ContactGroup(letter: "A", contacts: [Contact(id: "1", displayName: "Alex", avatarUrl: nil)])
    ]
    fixture.getAllContactsGrouped.stub(contactGroups)
    let viewModel = await fixture.loadedViewModel()
    fixture.toggleContactSelection.stub(throwing: KotlinException("Contact not found: 1"))

    viewModel.onContactClicked("1")
    await advanceUntilIdle(viewModel)

    #expect(viewModel.state.contactGroups == contactGroups)
    #expect(!viewModel.state.hasSelectedContacts)
    #expect(fixture.errorHandler.errors.map(\.message) == ["Contact not found: 1"])
  }

  @Test("a refused start sends no event")
  func refusedStartSendsNoEvent() async {
    let viewModel = await fixture.loadedViewModel()
    let log = NewContactEventLog(viewModel)
    fixture.startChatWithSelectedContacts.stub(throwing: KotlinException("No contacts selected"))

    viewModel.onStartChatClicked()
    await advanceUntilIdle(viewModel)

    #expect(log.events.isEmpty)
    #expect(fixture.errorHandler.errors.map(\.message) == ["No contacts selected"])
  }

  @Test("a cancelled load is no error and shows no banner")
  func cancelledLoad() async {
    fixture.getAllContactsGrouped.stub(throwing: CancellationError())

    let viewModel = await fixture.loadedViewModel()

    #expect(viewModel.state.error == nil)
    #expect(fixture.errorHandler.errors.isEmpty)
  }

  @Test("a cancelled toggle or start shows no banner and sends no event")
  func cancelledToggleAndStart() async {
    let viewModel = await fixture.loadedViewModel()
    let log = NewContactEventLog(viewModel)
    fixture.toggleContactSelection.stub(throwing: CancellationError())
    fixture.startChatWithSelectedContacts.stub(throwing: CancellationError())

    viewModel.onContactClicked("1")
    viewModel.onStartChatClicked()
    await advanceUntilIdle(viewModel)

    #expect(fixture.errorHandler.errors.isEmpty)
    #expect(fixture.getAllContactsGrouped.calls.count == 1)
    #expect(log.events.isEmpty)
  }

  @Test("Start shows only with a selection on the Contacts tab")
  func startButtonVisibility() {
    var state = NewContactUiState(hasSelectedContacts: true)
    #expect(state.showsStartButton)
    state.currentFilter = .scanCode
    #expect(!state.showsStartButton)
    state.currentFilter = .contacts
    state.hasSelectedContacts = false
    #expect(!state.showsStartButton)
  }
}
