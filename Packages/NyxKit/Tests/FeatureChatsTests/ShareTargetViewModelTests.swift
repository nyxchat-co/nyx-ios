import NyxDesignSystem
import NyxDomain
import NyxFoundation
import NyxL10n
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

/// The picker's view model over `source`, sharing to several chats through the real use case.
@MainActor
func shareTargetViewModel(
  _ source: StubNoParamsUseCase<AsyncThrowingStream<[Conversation], any Error>>,
  messages: FakeMessageRepository = FakeMessageRepository(),
  groups: FakeGroupRepository = FakeGroupRepository(), store: PendingShareStore,
  rig: SelectionTestRig = SelectionTestRig(),
  notifier: InAppNotifier = InAppNotifier(announce: { _ in })
) -> ShareTargetViewModel {
  let access = FakeNotificationAccessRepository()
  access.requestNeeded = false
  return ShareTargetViewModel(
    getConversationsUseCase: source, filterShareTargetsUseCase: FilterShareTargetsUseCase(),
    openNoteToSelfUseCase: OpenNoteToSelfUseCase(messageRepository: messages),
    shareToChatsUseCase: ShareToChatsUseCase(
      messageRepository: messages, groupRepository: groups,
      classifyPicked: ClassifyPickedAttachmentsUseCase(pickedSources: FakePickedSourceRepository()),
      sendAttachments: SendAttachmentsUseCase(
        messageRepository: messages, outgoingAttachments: FakeOutgoingAttachmentRepository(),
        whistleAttachments: FakeWhistleAttachmentsRepository(),
        transfers: FakeAttachmentTransferRepository(),
        requestNotificationPermission: RequestNotificationPermissionUseCase(
          accessRepository: access, pushAllowed: { true },
          prompter: RecordingNotificationPermissionPrompter())),
      pendingShare: store),
    selection: rig.selection(), pendingShare: store, notifier: notifier,
    observeChatSetup: ObserveChatSetupUseCase(directory: rig.chatSetups))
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
  private let groups = FakeGroupRepository()
  private let notifier = InAppNotifier(announce: { _ in })
  private let shared = SharedContent(media: ["nyx-pick://image-1"], text: "look")
  private let sharedText = SharedContent(text: "look")

  private func conversation(
    _ id: String, _ name: String, status: ConversationStatus = .active,
    type: ConversationType = .group
  ) -> Conversation {
    Conversation(
      id: id, name: name, participants: [], lastMessage: nil, unreadCount: 0, isPinned: false,
      createdAt: 0, updatedAt: 0, type: type, status: status, avatarUrl: nil)
  }

  private func build(
    _ source: StubNoParamsUseCase<AsyncThrowingStream<[Conversation], any Error>>
  ) -> ShareTargetViewModel {
    shareTargetViewModel(
      source, messages: messages, groups: groups, store: store, rig: rig, notifier: notifier)
  }

  private func viewModel(
    _ conversations: Conversation...
  ) async -> ShareTargetViewModel {
    let viewModel = build(
      StubNoParamsUseCase<AsyncThrowingStream<[Conversation], any Error>>(
        answer: { TestStreams.of(conversations) }))
    groups.stub { $0.getOurGroupDid = { _ in "did:peer:2.Ez6LSgroupus" } }
    messages.stub { stubs in
      stubs.getConversationById = { id in conversations.first { $0.id == id } }
    }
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

  @Test("should not offer a chat this linked device cannot write in yet")
  func leavesOutAChatNotSetUp() async {
    rig.chatSetups.set(["b"])

    let vm = await viewModel(conversation("a", "Family"), conversation("b", "Work"))

    #expect(vm.state.targets.chats.map(\.id) == ["a"])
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
    #expect(!store.chooseTarget(shared, "a"))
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

  // MARK: A selection

  @Test(
    "should pick by a long press and by taps after it, at most ten, never a whistle, and leave the selection on Back"
  )
  func picksSeveral() async {
    let chats = (1...11).map { conversation("\($0)", "Chat \($0)") }
    let vm = await viewModel(
      chats[0], chats[1], chats[2], chats[3], chats[4], chats[5], chats[6], chats[7], chats[8],
      chats[9], chats[10], conversation("w", "Org", type: .whistle))
    let log = ShareTargetEventLog(vm)
    store.offer(sharedText)

    vm.onTargetSelected("w")
    #expect(!vm.state.isSelecting)
    vm.onTargetSelected("1")
    for id in 2...11 { vm.onTargetClicked("\(id)") }
    vm.onTargetClicked("w")

    #expect(vm.state.selectedIds == (1...10).map(String.init))
    #expect(vm.state.text == "look")
    vm.onTextChanged("mine")
    vm.onTargetClicked("1")
    #expect(vm.state.selectedIds.count == 9)

    vm.onCancel()

    #expect(!vm.state.isSelecting)
    #expect(vm.state.text == "look")
    #expect(log.events.isEmpty)
    #expect(store.isAwaitingTarget)
  }

  @Test("should open the one chat picked with the edited text, and send nothing")
  func opensTheOnlyOne() async {
    let vm = await viewModel(conversation("a", "Family"))
    let log = ShareTargetEventLog(vm)
    store.offer(shared)

    vm.onTargetSelected("a")
    vm.onTextChanged("mine")
    vm.onSend()

    await waitUntil { log.events.count == 1 }
    #expect(log.events == [.openChat(conversationId: "a")])
    #expect(store.claim("a") == SharedContent(media: shared.media, text: "mine"))
  }

  @Test("should send to several chats, say so and leave the picker")
  func sendsToSeveral() async {
    let vm = await viewModel(conversation("a", "Family"), conversation("b", "Work"))
    let log = ShareTargetEventLog(vm)
    store.offer(sharedText)

    vm.onTargetSelected("a")
    vm.onTargetSelected("b")
    vm.onSend()
    vm.onSend()

    await waitUntil { log.events.count == 1 }
    #expect(log.events == [.navigateBack])
    #expect(notifier.current?.notice.title == L10n.string(.forwardStarted))
    let stores = messages.calls.filter { call in
      if case .storeForSending = call { true } else { false }
    }
    #expect(stores.count == 1)
  }

  @Test("should keep the picker and say why when the share could not be stored")
  func saysWhyNothingWasSent() async {
    let vm = await viewModel(conversation("a", "Family"), conversation("b", "Work"))
    let log = ShareTargetEventLog(vm)
    messages.stub { $0.storeForSending = { _ in throw TestFailure("disk full") } }
    store.offer(sharedText)

    vm.onTargetSelected("a")
    vm.onTargetSelected("b")
    vm.onSend()

    await waitUntil { vm.state.error != nil }
    #expect(vm.state.error == .shareErrorCannotShare)
    #expect(!vm.state.isSending)
    #expect(vm.state.selectedIds == ["a", "b"])
    #expect(store.isAwaitingTarget)
    #expect(log.events.isEmpty)
  }

  @Test("should start over when another share takes this one's place, and say when it is gone")
  func followsTheShareThatWaits() async {
    let vm = await viewModel(conversation("a", "Family"), conversation("b", "Work"))
    let log = ShareTargetEventLog(vm)
    store.offer(sharedText)
    vm.onTargetSelected("a")
    vm.onTargetSelected("b")

    store.offer(shared)
    vm.onSend()

    #expect(!vm.state.isSelecting, "chats picked for one thing never get another")
    #expect(log.events.isEmpty)
    #expect(messages.calls.isEmpty)

    vm.onTargetSelected("a")
    vm.onTargetSelected("b")
    store.cancel()
    vm.onSend()

    await waitUntil { log.events.count == 1 }
    #expect(log.events == [.navigateBack])
    #expect(notifier.current?.notice.title == L10n.string(.shareErrorCannotShare))
  }

  @Test("should pick a hidden note to self only once the secret code was right")
  func hiddenNoteIsPickedWithTheCode() async {
    var hidden = Conversation.noteToSelf(id: "note-1")
    hidden.isHidden = true
    let note = hidden
    messages.stub { $0.getOrCreateNoteToSelf = { note } }
    rig.isHiddenCodeSet.stub(true)
    let vm = await viewModel()
    store.offer(sharedText)

    vm.onTargetSelected(Conversation.noteToSelfStandInId)

    #expect(await waitUntil { vm.selection.state.awaitingCode })
    #expect(!vm.state.isSelecting)
    vm.selection.onCode(SelectionTestRig.code)
    #expect(await waitUntil { vm.state.selectedIds == [Conversation.noteToSelfStandInId] })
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
    let vm = build(source)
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
    let vm = build(
      StubNoParamsUseCase<AsyncThrowingStream<[Conversation], any Error>>(
        answer: { TestStreams.failing(Boom()) }))

    vm.onAppear()
    await advanceUntilIdle(vm)

    #expect(!vm.state.isLoading)
    #expect(vm.state.targets.isEmpty)
  }
}
