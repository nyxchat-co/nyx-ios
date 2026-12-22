import NyxDesignSystem
import NyxDomain
import NyxFoundation
import NyxTestSupport
import Testing

@testable import FeatureChats

/// The events a view model sends from the moment the log is made.
@MainActor
final class ShareTargetEventLog {
  private(set) var events: [ShareTargetEvent] = []

  init(_ viewModel: ShareTargetViewModel) {
    let stream = viewModel.events
    Task { @MainActor in
      for await event in stream { self.events.append(event) }
    }
  }
}

/// "Share to": nyx-android's `ShareTargetViewModelTest`, case for case, under its names, and the
/// cases of what iOS adds: the load at the first appearance and the view model cleared by the back
/// gesture. Android verifies its navigation handler; these read the events.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ShareTargetViewModelTests {
  private let store = PendingShareStore()
  private let rig = SelectionTestRig()
  private let messages = FakeMessageRepository()
  private let shared = SharedContent(media: ["nyx-pick://image-1"], text: "look")

  private func conversation(
    _ id: String, _ name: String, status: ConversationStatus = .active,
    type: ConversationType = .group
  ) -> Conversation {
    Conversation(
      id: id, name: name, participants: [], lastMessage: nil, unreadCount: 0, isPinned: false,
      createdAt: 0, updatedAt: 0, type: type, status: status, avatarUrl: nil)
  }

  private func viewModel(
    _ conversations: Conversation...
  ) async -> ShareTargetViewModel {
    let viewModel = ShareTargetViewModel(
      getConversationsUseCase: StubNoParamsUseCase<AsyncThrowingStream<[Conversation], any Error>>(
        answer: { TestStreams.of(conversations) }),
      filterShareTargetsUseCase: FilterShareTargetsUseCase(),
      openNoteToSelfUseCase: OpenNoteToSelfUseCase(messageRepository: messages),
      selection: rig.selection(), pendingShare: store)
    viewModel.onAppear()
    await advanceUntilIdle(viewModel)
    return viewModel
  }

  private func awaitingTarget() async -> SharedContent? {
    var iterator = store.awaitingTarget.makeAsyncIterator()
    return await iterator.next() ?? nil
  }

  @Test("should list only the conversations that can take the share")
  func listsOnlyThoseThatCanTakeIt() async {
    let vm = await viewModel(
      conversation("a", "Family"),
      conversation("b", "Closed whistle", status: .closed, type: .whistle),
      conversation("c", "Waiting", status: .pending))

    #expect(!vm.state.isLoading)
    #expect(vm.state.targets.chats.map(\.id) == ["a"])
    #expect(vm.state.targets.whistles.isEmpty)
  }

  @Test("should narrow the list by the search text")
  func narrowsBySearch() async {
    let vm = await viewModel(conversation("a", "Family"), conversation("b", "Work"))

    vm.onQueryChanged("wor")

    #expect(vm.state.query == "wor")
    #expect(vm.state.targets.chats.map(\.id) == ["b"])
  }

  @Test(
    "should hand the share to the chosen chat, open it in place of the picker, and send nothing")
  func handsTheShareToTheChosenChat() async {
    let vm = await viewModel(conversation("a", "Family"), conversation("b", "Work"))
    let log = ShareTargetEventLog(vm)
    store.offer(shared)

    vm.onTargetClicked("b")

    await waitUntil { log.events.count == 1 }
    #expect(log.events == [.openChat(conversationId: "b")])
    #expect(await awaitingTarget() == nil, "the picker no longer waits for a target")
    #expect(store.claim("a") == nil, "another chat gets nothing")
    #expect(store.claim("b") == shared)
  }

  @Test("should leave the picker when the share is already gone")
  func leavesWhenTheShareIsGone() async {
    let vm = await viewModel(conversation("a", "Family"))
    let log = ShareTargetEventLog(vm)

    vm.onTargetClicked("a")

    await waitUntil { log.events.count == 1 }
    #expect(log.events == [.navigateBack])
  }

  @Test("should drop the share and go back when the user cancels")
  func dropsTheShareOnCancel() async {
    let vm = await viewModel(conversation("a", "Family"))
    let log = ShareTargetEventLog(vm)
    store.offer(shared)

    vm.onCancel()

    await waitUntil { log.events.count == 1 }
    #expect(await awaitingTarget() == nil)
    #expect(!store.chooseTarget("a"))
    #expect(log.events == [.navigateBack])
  }

  @Test("should ignore a second tap once a conversation was chosen")
  func ignoresASecondTap() async {
    let vm = await viewModel(conversation("a", "Family"), conversation("b", "Work"))
    let log = ShareTargetEventLog(vm)
    store.offer(shared)

    vm.onTargetClicked("a")
    vm.onTargetClicked("b")

    await waitUntil { log.events.count == 1 }
    #expect(log.events == [.openChat(conversationId: "a")])
    #expect(store.claim("a") == shared)
  }

  @Test("should create the note to self on pick and open it with the share")
  func createsTheNoteOnPick() async {
    messages.stub { $0.getOrCreateNoteToSelf = { .noteToSelf(id: "note-1") } }
    let vm = await viewModel(conversation("a", "Family"))
    let log = ShareTargetEventLog(vm)
    store.offer(shared)

    #expect(vm.state.targets.note?.id == Conversation.noteToSelfStandInId)
    vm.onTargetClicked(Conversation.noteToSelfStandInId)

    await waitUntil { log.events.count == 1 }
    #expect(log.events == [.openChat(conversationId: "note-1")])
    #expect(store.claim("note-1") == shared)
  }

  @Test("should not open a hidden note to self without the secret code")
  func hiddenNoteNeedsTheCode() async {
    var hidden = Conversation.noteToSelf(id: "note-1")
    hidden.isHidden = true
    let note = hidden
    messages.stub { $0.getOrCreateNoteToSelf = { note } }
    rig.isHiddenCodeSet.stub(true)
    let vm = await viewModel()
    let log = ShareTargetEventLog(vm)
    store.offer(shared)

    vm.onTargetClicked(Conversation.noteToSelfStandInId)
    await advanceUntilIdle(vm)

    // The code check runs as a job of the selection, which `advanceUntilIdle` does not follow
    #expect(await waitUntil { vm.selection.state.awaitingCode })
    #expect(log.events.isEmpty)
    #expect(store.claim("note-1") == nil)
  }

  // MARK: What iOS adds

  @Test("a view model cleared without a choice, by the back gesture, drops the share")
  func clearedWithoutAChoice() async {
    let vm = await viewModel(conversation("a", "Family"))
    store.offer(shared)

    vm.clear()

    #expect(await awaitingTarget() == nil)
    #expect(!store.isAwaitingTarget)
  }

  @Test("a view model cleared after a choice leaves the share to the chat")
  func clearedAfterAChoice() async {
    let vm = await viewModel(conversation("a", "Family"))
    store.offer(shared)
    vm.onTargetClicked("a")

    vm.clear()

    #expect(store.claim("a") == shared)
  }

  @Test("a view model cleared after Cancel does not drop a newer share")
  func clearedAfterCancel() async {
    let vm = await viewModel(conversation("a", "Family"))
    store.offer(shared)
    vm.onCancel()
    let newer = SharedContent(text: "newer")
    store.offer(newer)

    vm.clear()

    #expect(await awaitingTarget() == newer)
  }

  @Test("building the view model loads nothing; the first appearance does, once")
  func loadsAtTheFirstAppearance() async {
    let family = conversation("a", "Family")
    let source = StubNoParamsUseCase<AsyncThrowingStream<[Conversation], any Error>>(
      answer: { TestStreams.of([family]) })
    let vm = ShareTargetViewModel(
      getConversationsUseCase: source, filterShareTargetsUseCase: FilterShareTargetsUseCase(),
      openNoteToSelfUseCase: OpenNoteToSelfUseCase(messageRepository: messages),
      selection: rig.selection(), pendingShare: store)
    #expect(source.callCount == 0)
    #expect(vm.state.isLoading)

    vm.onAppear()
    vm.onAppear()
    await advanceUntilIdle(vm)

    #expect(source.callCount == 1)
    #expect(vm.state.targets.chats.map(\.id) == ["a"])
  }

  @Test("a failing conversation stream ends the loading with nothing to share to")
  func aFailingStream() async {
    struct Boom: Error {}
    let vm = ShareTargetViewModel(
      getConversationsUseCase: StubNoParamsUseCase<AsyncThrowingStream<[Conversation], any Error>>(
        answer: { TestStreams.failing(Boom()) }),
      filterShareTargetsUseCase: FilterShareTargetsUseCase(),
      openNoteToSelfUseCase: OpenNoteToSelfUseCase(messageRepository: messages),
      selection: rig.selection(), pendingShare: store)

    vm.onAppear()
    await advanceUntilIdle(vm)

    #expect(!vm.state.isLoading)
    #expect(vm.state.targets.isEmpty)
  }
}
