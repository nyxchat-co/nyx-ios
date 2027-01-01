import NyxDesignSystem
import NyxFoundation
import NyxL10n
import NyxTestSupport
import Testing
import os

@testable import FeatureSettings
@testable import NyxDomain

/// Settings, Delete account: nyx-android's `DeleteAccountViewModelTest`. Nothing is deleted before
/// the confirmation and a right PIN; a failure offers a retry and an erase of this phone only.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct DeleteAccountViewModelTests {
  private final class Channel: AccountCloseChannel {
    let timeline: Timeline
    let answers: OSAllocatedUnfairLock<Bool>

    init(_ timeline: Timeline, answers: Bool = true) {
      self.timeline = timeline
      self.answers = OSAllocatedUnfairLock(initialState: answers)
    }

    func connect() async -> Bool { true }

    func sendPage(_ dids: [String], last: Bool) async -> Bool {
      timeline.record("frame")
      return answers.withLock { $0 }
    }

    func expectClose(_ expected: Bool) {}

    func stopAdvertising(_ stopped: Bool) {}
  }

  private let timeline = Timeline()
  private let channel: Channel
  private let validatePin = StubUseCase<ValidatePinUseCase.Params, ValidatePinUseCase.Result>(
    .success)

  private let messages = FakeMessageRepository()
  private let groups = FakeGroupRepository()
  private let isMaximum = OSAllocatedUnfairLock(initialState: false)

  init() { channel = Channel(timeline) }

  /// Two groups we administer, each with Bob to take over; the second is hidden. Leaving one hands
  /// it over.
  private func givenAdminGroups() {
    let conversations = ["g", "secret"].map { id in
      Conversation(
        id: id, name: id, participants: [], lastMessage: nil, unreadCount: 0, isPinned: false,
        createdAt: 0, updatedAt: 0, type: .group, status: .active, avatarUrl: nil,
        isHidden: id == "secret")
    }
    let left = OSAllocatedUnfairLock(initialState: Set<String>())
    messages.stub { $0.getConversationsIncludingHidden = { TestStreams.of(conversations) } }
    groups.stub {
      $0.observeGroupAdmin = { id in
        TestStreams.of(
          GroupAdmin(isUs: !left.withLock { $0.contains(id) }, successors: ["did:b"]))
      }
      $0.getGroupMembers = { _ in TestStreams.of([GroupMember(name: "Bob", groupDid: "did:b")]) }
      $0.getOurGroupDid = { "did:us-\($0)" }
      $0.leaveGroup = { id in
        _ = left.withLock { $0.insert(id) }
        return .success(GroupFanOutResult(sent: 1, queued: 0))
      }
    }
  }

  private func makeViewModel(wipeThrows: Bool = false) -> DeleteAccountViewModel {
    let messages = messages
    let groups = groups
    let isMaximum = isMaximum
    let timeline = timeline
    let channel = channel
    return DeleteAccountViewModel(
      deleteAccount: {
        DeleteAccountUseCase(
          inviteRepository: FakeInviteRepository(),
          mediatorRoutingRepository: FakeMediatorRoutingRepository(),
          mailboxRegistry: FakeMailboxRegistry(), mailboxVerdict: { _ in false },
          channel: channel,
          handOver: HandOverGroupsUseCase(
            messages: messages, groups: groups, mailboxes: FakeMailboxRegistry(),
            mailboxVerdict: { _ in false },
            isMaximum: { isMaximum.withLock { $0 } }, isMain: { true },
            ownMoveEnds: { _ in [] }),
          retire: {
            timeline.record("wipe")
            if wipeThrows { throw TestFailure("db") }
          })
      },
      pinStepUp: PinStepUpTesting.stepUp(validate: validatePin))
  }

  @Test("the button asks first and runs nothing")
  func buttonAsksFirst() {
    let viewModel = makeViewModel()

    viewModel.onDeleteClicked()

    #expect(viewModel.state.confirming)
    #expect(viewModel.stepUp.state == nil)
    #expect(timeline.events.isEmpty)
  }

  @Test("a confirmed delete runs only after the right PIN")
  func runsAfterTheRightPin() async {
    let viewModel = makeViewModel()

    viewModel.onDeleteClicked()
    viewModel.onConfirmed()
    #expect(!viewModel.state.confirming)
    #expect(viewModel.stepUp.state != nil)
    #expect(timeline.events.isEmpty)

    _ = await PinStepUpTesting.pass(viewModel.stepUp)
    _ = await PinStepUpTesting.wait { timeline.events.contains("wipe") }

    #expect(timeline.events == ["frame", "wipe"])
  }

  @Test("dismissing the confirmation or the PIN prompt deletes nothing")
  func dismissingDeletesNothing() async {
    let viewModel = makeViewModel()

    viewModel.onDeleteClicked()
    viewModel.onConfirmDismissed()
    viewModel.onDeleteClicked()
    viewModel.onConfirmed()
    viewModel.stepUp.dismiss()

    #expect(timeline.events.isEmpty)
    #expect(viewModel.state == DeleteAccountUiState(confirming: false))
  }

  @Test("a failed delete shows the failure and Try again runs it again")
  func failedDeleteCanBeRetried() async {
    channel.answers.withLock { $0 = false }
    let viewModel = makeViewModel()
    viewModel.onConfirmed()
    _ = await PinStepUpTesting.pass(viewModel.stepUp)
    _ = await PinStepUpTesting.wait { viewModel.state.failed }
    #expect(viewModel.state.failed)
    #expect(!viewModel.state.working)
    #expect(!timeline.events.contains("wipe"))

    channel.answers.withLock { $0 = true }
    viewModel.onRetry()
    _ = await PinStepUpTesting.wait { timeline.events.contains("wipe") }

    #expect(timeline.events.last == "wipe")
  }

  @Test("lists the admin groups with who gets each, without the hidden ones")
  func listsAdminGroups() async {
    givenAdminGroups()
    let viewModel = makeViewModel()

    viewModel.onAppear()
    _ = await PinStepUpTesting.wait { !viewModel.groups.isEmpty }

    #expect(viewModel.groups.map(\.groupId) == ["g"])
    #expect(
      viewModel.groups.map(DeleteAccountScreen.nextAdminLine)
        == [L10n.string(.deleteAccountGroupNext, "Bob")])
    #expect(viewModel.handsOver)
    #expect(
      DeleteAccountScreen.limitKeys(handsOver: viewModel.handsOver).first
        == .deleteAccountLimitContactsHandover)
  }

  @Test("at Maximum the screen knows it hands nothing over and lists no group")
  func knowsItHandsNothingOver() async {
    givenAdminGroups()
    isMaximum.withLock { $0 = true }
    let viewModel = makeViewModel()

    viewModel.onAppear()
    _ = await PinStepUpTesting.wait { !viewModel.handsOver }

    #expect(!viewModel.handsOver)
    #expect(viewModel.groups.isEmpty)
    #expect(
      DeleteAccountScreen.limitKeys(handsOver: viewModel.handsOver).first
        == .deleteAccountLimitContacts)
  }

  @Test("a failure after a handover says so from then on, and the list is read again")
  func failureAfterAHandOver() async {
    givenAdminGroups()
    channel.answers.withLock { $0 = false }
    let viewModel = makeViewModel()
    viewModel.onAppear()
    _ = await PinStepUpTesting.wait { !viewModel.groups.isEmpty }
    viewModel.onConfirmed()
    _ = await PinStepUpTesting.pass(viewModel.stepUp)
    _ = await PinStepUpTesting.wait { viewModel.state.failed && viewModel.groups.isEmpty }
    #expect(viewModel.state.groupsLeft)
    #expect(viewModel.groups.isEmpty)

    // The next try finds nothing left to hand over
    let frames = timeline.events.count
    viewModel.onRetry()
    _ = await PinStepUpTesting.wait {
      timeline.events.count == 2 * frames && viewModel.state.failed
    }

    #expect(viewModel.state.groupsLeft)
  }

  @Test("Erase this phone only wipes without the server call")
  func eraseOnlyWipesWithoutAFrame() async {
    let viewModel = makeViewModel()

    viewModel.onEraseOnly()
    _ = await PinStepUpTesting.wait { timeline.events.contains("wipe") }

    #expect(timeline.events == ["wipe"])
  }

  @Test("a wipe that failed after the server delete offers only Erase this phone only")
  func wipeFailureOffersOnlyEraseOnly() async {
    let viewModel = makeViewModel(wipeThrows: true)
    viewModel.onConfirmed()
    _ = await PinStepUpTesting.pass(viewModel.stepUp)
    _ = await PinStepUpTesting.wait { viewModel.state.wipeFailed }

    #expect(viewModel.state.wipeFailed)
    #expect(!viewModel.state.failed)
    #expect(!viewModel.state.working)
  }
}
