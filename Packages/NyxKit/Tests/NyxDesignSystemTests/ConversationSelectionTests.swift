import NyxDomain
import NyxFoundation
import NyxTestSupport
import Testing

@testable import NyxDesignSystem

/// The multi-select of the chat list, the Whistles list and the hidden list: nyx-android's
/// `ConversationSelectionTest`. Each case drives the selection as a screen does, over the rig's
/// recording stubs.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct ConversationSelectionTests {
  private let rig = SelectionTestRig()

  private func row(
    _ id: String, type: ConversationType = .direct, status: ConversationStatus = .active,
    isPinned: Bool = false, isMuted: Bool = false, archived: Bool = false, unread: Int = 0,
    markedUnread: Bool = false
  ) -> Conversation {
    Conversation(
      id: id, name: "Name \(id)", participants: [], lastMessage: nil, unreadCount: unread,
      isPinned: isPinned, mutedUntil: isMuted ? .max : nil, createdAt: 0, updatedAt: 0, type: type,
      status: status, avatarUrl: nil, orgId: type == .whistle ? "org" : nil,
      markedUnread: markedUnread, isArchived: archived)
  }

  /// The bulk writes the fake repository took.
  private var writes: [FakeMessageRepository.Call] {
    rig.messages.calls.filter {
      switch $0 {
      case .setConversationsPinned, .setConversationsMuted, .setConversationsArchived,
        .setConversationsMarkedUnread, .setConversationsHidden, .markConversationsRead:
        true
      default:
        false
      }
    }
  }

  // MARK: Entering, toggling and leaving

  @Test("a long press enters selection mode with that row selected")
  func longPressEnters() {
    let selection = rig.selection()

    selection.onLongPress(row("a"))

    #expect(selection.state.isSelecting)
    #expect(selection.state.selectedIds == ["a"])
    #expect(selection.state.count == 1)
  }

  @Test("a tap toggles in selection mode, takes no part outside it, and the last tap leaves")
  func tapToggles() {
    let selection = rig.selection()
    #expect(!selection.onRowTap(row("a")))

    selection.onLongPress(row("a"))
    #expect(selection.onRowTap(row("b")))
    #expect(selection.state.selectedIds == ["a", "b"])
    #expect(selection.onRowTap(row("a")))
    #expect(selection.state.selectedIds == ["b"])
    #expect(selection.onRowTap(row("b")))

    #expect(!selection.state.isSelecting)
    #expect(selection.state == ConversationSelectionState())
  }

  @Test("Select all takes every row once, and nothing for no rows")
  func selectAll() {
    let selection = rig.selection()

    selection.selectAll([])
    #expect(!selection.state.isSelecting)

    selection.selectAll([row("a"), row("b"), row("a")])
    #expect(selection.state.selectedIds == ["a", "b"])
    #expect(selection.state.count == 2)
  }

  @Test("a selected row that is gone leaves the selection, and the last one ends the mode")
  func rowsChanged() {
    let selection = rig.selection()
    selection.selectAll([row("a"), row("b")])

    selection.onRowsChanged([row("b", isPinned: true), row("c")])
    #expect(selection.state.selectedIds == ["b"])
    // The rows are read again: b is pinned now, so the sheet offers Unpin
    #expect(selection.state.actions.contains(.unpin))

    selection.onRowsChanged([row("c")])
    #expect(!selection.state.isSelecting)
  }

  @Test("exit drops the selection and everything pending")
  func exitDropsAll() {
    let selection = rig.selection()
    selection.onLongPress(row("a"))
    selection.onAction(.delete)
    #expect(selection.state.hasDialog)

    selection.exit()

    #expect(selection.state == ConversationSelectionState())
  }

  // MARK: Actions

  @Test("an action the selection does not offer is ignored")
  func unofferedActionIsIgnored() async {
    let selection = rig.selection()
    selection.onLongPress(row("a", type: .whistle))

    // A whistle has no pin
    selection.onAction(.pin)
    await selection.idle()

    #expect(writes.isEmpty)
    #expect(selection.state.isSelecting)
  }

  @Test("Pin, Mark read and Mark unread each write the selected ids in the order selected")
  func bulkWrites() async {
    let selection = rig.selection()
    selection.onLongPress(row("b", unread: 2))
    selection.onRowTap(row("a", unread: 1))
    selection.onAction(.pin)
    await selection.idle()

    selection.onLongPress(row("b", unread: 2))
    selection.onAction(.markRead)
    await selection.idle()

    selection.onLongPress(row("c"))
    selection.onAction(.markUnread)
    await selection.idle()

    #expect(
      writes == [
        .setConversationsPinned(conversationIds: ["b", "a"], pinned: true),
        .markConversationsRead(conversationIds: ["b"]),
        .setConversationsMarkedUnread(conversationIds: ["c"], unread: true),
      ])
    #expect(!selection.state.isSelecting)
  }

  @Test("a delete of several chats tells of them all before the first is deleted")
  func deleteSpreads() async {
    let selection = rig.selection()
    selection.onLongPress(row("a"))
    selection.onRowTap(row("b"))
    selection.onAction(.delete)
    selection.onConfirm(alsoOnOtherSide: true)
    await selection.idle()

    #expect(rig.told.withLock { $0 } == [["a", "b"]])
  }

  @Test("a chat not set up is deleted here only, and its other side is not offered")
  func notSetUpDeletesHereOnly() async {
    rig.chatSetups.set(["a"])
    let selection = rig.selection()
    selection.onLongPress(row("a"))
    #expect(await waitUntil { !selection.state.deleteReachesOtherSide })

    selection.onAction(.delete)
    selection.onConfirm(alsoOnOtherSide: true)
    await selection.idle()

    #expect(rig.deleteConversation.calls.map(\.forEveryone) == [false])
  }

  @Test("a mixed selection of muted and unmuted rows offers Mute, and a muted one Unmute")
  func mixedMute() async {
    let selection = rig.selection()
    selection.onLongPress(row("a"))
    selection.onRowTap(row("b", isMuted: true))
    #expect(selection.state.actions.contains(.mute))
    #expect(!selection.state.actions.contains(.unmute))

    selection.onAction(.mute)
    selection.onMuteDuration(.always)
    await selection.idle()

    selection.onLongPress(row("b", isMuted: true))
    #expect(selection.state.actions.contains(.unmute))
    selection.onAction(.unmute)
    await selection.idle()

    #expect(
      writes == [
        .setConversationsMuted(conversationIds: ["a", "b"], mutedUntil: .max),
        .setConversationsMuted(conversationIds: ["b"], mutedUntil: nil),
      ])
  }

  @Test("Mute asks how long: a dismissed sheet writes nothing, a choice mutes from now for it")
  func muteAsksHowLong() async {
    let selection = rig.selection()
    selection.onLongPress(row("a"))

    selection.onAction(.mute)
    #expect(selection.state.awaitingMuteDuration && selection.state.hasDialog)
    selection.onMuteDismissed()
    #expect(!selection.state.awaitingMuteDuration && selection.state.isSelecting)
    #expect(writes.isEmpty)

    selection.onAction(.mute)
    selection.onMuteDuration(.day)
    await selection.idle()

    #expect(
      writes == [
        .setConversationsMuted(
          conversationIds: ["a"], mutedUntil: SelectionTestRig.now + 86_400_000)
      ])
    #expect(!selection.state.isSelecting)
  }

  @Test("Archive writes at once, and an archived row is offered Unarchive")
  func archive() async {
    let selection = rig.selection()
    selection.onLongPress(row("a"))
    selection.onAction(.archive)
    await selection.idle()

    selection.onLongPress(row("a", archived: true))
    #expect(selection.state.actions.contains(.unarchive))
    selection.onAction(.unarchive)
    await selection.idle()

    #expect(
      writes == [
        .setConversationsArchived(conversationIds: ["a"], archived: true),
        .setConversationsArchived(conversationIds: ["a"], archived: false),
      ])
  }

  @Test("in the hidden list the selection offers Unhide in place of Hide, and Unhide writes")
  func unhide() async {
    let selection = rig.selection(inHiddenList: true)
    selection.onLongPress(row("a"))

    #expect(selection.state.actions.contains(.unhide))
    #expect(!selection.state.actions.contains(.hide))

    selection.onAction(.unhide)
    await selection.idle()

    #expect(writes == [.setConversationsHidden(conversationIds: ["a"], hidden: false)])
  }

  @Test("a failed write is logged without the ids, and the mode ends all the same")
  func failedWrite() async {
    rig.messages.stub { $0.setConversationsPinned = { _, _ in throw AppError.generalError() } }
    let selection = rig.selection()
    selection.onLongPress(row("a"))

    selection.onAction(.pin)
    await selection.idle()

    #expect(!selection.state.isSelecting)
    #expect(rig.errorHandler.errors.map(\.kind) == [.actionFailed])
  }

  // MARK: Confirmations

  @Test("Delete asks one confirmation for the whole selection, and deletes each row after it")
  func deleteAfterConfirmation() async {
    let selection = rig.selection()
    selection.onLongPress(row("a"))
    selection.onRowTap(row("b"))

    selection.onAction(.delete)
    #expect(selection.state.pendingConfirmation == .delete)
    #expect(selection.state.hasDialog)
    #expect(rig.deleteConversation.calls.isEmpty)

    selection.onConfirm()
    await selection.idle()

    #expect(rig.deleteConversation.calls.map(\.conversationId) == ["a", "b"])
    #expect(selection.state == ConversationSelectionState())
  }

  @Test("deleting the chat of a group we administer asks who takes over, and passes the one picked")
  func deleteAsksWhoTakesOver() async {
    let choice = SuccessorChoice(
      candidates: [
        SuccessorCandidate(groupDid: "did:a", name: "Ana"),
        SuccessorCandidate(groupDid: "did:b", name: "Bo"),
      ], chosen: "did:a", someNotListed: false)
    rig.askSuccessor.stub(answer: { _ in choice })
    let selection = rig.selection()
    selection.selectAll([row("g", type: .group)])

    selection.onAction(.delete)
    await selection.idle()
    #expect(selection.state.successors == choice)
    #expect(!selection.state.passesAdminOn)

    selection.onSuccessorChosen("did:b")
    selection.onConfirm()
    await selection.idle()

    #expect(rig.askSuccessor.calls == ["g"])
    #expect(rig.deleteConversation.calls.map(\.successor) == ["did:b"])
    #expect(selection.state.successors == nil)
  }

  @Test("among several chats nobody is asked, and the dialog says what becomes of the group")
  func deleteOfSeveralSaysSo() async {
    let choice = SuccessorChoice(candidates: [], chosen: nil, someNotListed: true)
    rig.askSuccessor.stub(answer: { _ in choice })
    let selection = rig.selection()
    selection.selectAll([
      row("a"), row("g", type: .group), row("left", type: .group, status: .closed),
    ])

    selection.onAction(.delete)
    await selection.idle()

    #expect(rig.askSuccessor.calls == ["g"])
    #expect(selection.state.passesAdminOn)
    #expect(selection.state.successors == nil)
    selection.onDismissConfirm()
    #expect(!selection.state.passesAdminOn)
  }

  @Test("a group only the main device leaves says so once, and is not counted as failed")
  func deleteOnLinkedAdmin() async {
    rig.deleteConversation.stub(answer: { params in
      params.conversationId == "g" ? .adminOnMainDevice : .success
    })
    let selection = rig.selection()
    selection.selectAll([row("g", type: .group), row("a")])

    selection.onAction(.delete)
    selection.onConfirm()
    await selection.idle()

    #expect(rig.errorHandler.errors.map(\.kind) == [.actionFailed])
    #expect(rig.deleteConversation.calls.map(\.conversationId) == ["g", "a"])
  }

  @Test("a dismissed confirmation runs nothing and keeps the selection")
  func dismissedConfirmation() async {
    let selection = rig.selection()
    selection.onLongPress(row("a"))
    selection.onAction(.delete)

    selection.onDismissConfirm()
    await selection.idle()

    #expect(selection.state.pendingConfirmation == nil)
    #expect(selection.state.selectedIds == ["a"])
    #expect(rig.deleteConversation.calls.isEmpty)
  }

  @Test("a delete that fails does not stop the rows after it")
  func deleteFailureContinues() async {
    rig.deleteConversation.stub(answer: { params in
      if params.conversationId == "a" { throw AppError.generalError() }
      return .success
    })
    let selection = rig.selection()
    selection.selectAll([row("a"), row("b")])
    selection.onAction(.delete)

    selection.onConfirm()
    await selection.idle()

    #expect(rig.deleteConversation.calls.map(\.conversationId) == ["a", "b"])
    // One line for the whole selection
    #expect(rig.errorHandler.errors.count == 1)
  }

  @Test("Close whistle asks one confirmation and closes the whistles that are not closed yet")
  func closeWhistles() async {
    let selection = rig.selection()
    selection.selectAll([
      row("w1", type: .whistle), row("w2", type: .whistle, status: .closed),
      row("w3", type: .whistle, status: .pending),
    ])
    #expect(selection.state.actions.contains(.closeWhistle))

    selection.onAction(.closeWhistle)
    #expect(selection.state.pendingConfirmation == .closeWhistle)
    #expect(rig.closeWhistle.calls.isEmpty)
    selection.onConfirm()
    await selection.idle()

    #expect(rig.closeWhistle.calls == ["w1", "w3"])
    #expect(!selection.state.isSelecting)
  }

  @Test("Close whistle is not offered with a chat in the selection")
  func closeNeedsOnlyWhistles() {
    let selection = rig.selection()
    selection.selectAll([row("w1", type: .whistle), row("a")])

    #expect(!selection.state.actions.contains(.closeWhistle))
  }

  @Test("a single row's confirmation words itself by the row's type and status")
  func soleRowWordsTheConfirmation() {
    let selection = rig.selection()

    selection.onLongPress(row("w1", type: .whistle, status: .pending))
    #expect(selection.state.soleType == .whistle)
    #expect(selection.state.soleStatus == .pending)

    selection.onRowTap(row("a"))
    #expect(selection.state.soleType == nil)
    #expect(selection.state.soleStatus == nil)
  }

  // MARK: Hide

  @Test("Hide asks the code, not the PIN, and the right code hides the selected ids")
  func hideAsksTheCode() async {
    rig.isHiddenCodeSet.stub(true)
    let selection = rig.selection()
    selection.selectAll([row("a"), row("b")])

    selection.onAction(.hide)
    await selection.idle()

    #expect(selection.state.awaitingCode)
    #expect(selection.stepUp.state == nil)
    #expect(writes.isEmpty)

    selection.onCode(SelectionTestRig.code)
    await selection.idle()

    #expect(writes == [.setConversationsHidden(conversationIds: ["a", "b"], hidden: true)])
    #expect(selection.state == ConversationSelectionState())
    #expect(rig.setHiddenCode.calls.isEmpty)
  }

  @Test(
    "a wrong code and a dismissed sheet hide nothing, from the bar and from a row's sheet",
    arguments: [false, true], [false, true])
  func hideNeedsTheRightCode(fromSheet: Bool, wrong: Bool) async {
    rig.isHiddenCodeSet.stub(true)
    let selection = rig.selection()
    if fromSheet {
      selection.actOn(row("a"), .hide)
    } else {
      selection.onLongPress(row("a"))
      selection.onAction(.hide)
    }
    await selection.idle()
    #expect(selection.state.awaitingCode)

    if wrong {
      selection.onCode(SelectionTestRig.wrongCode)
    } else {
      selection.onCodeDismissed()
    }
    await selection.idle()
    selection.onCode(SelectionTestRig.code)
    await selection.idle()

    #expect(writes.isEmpty)
    #expect(!selection.state.awaitingCode)
    #expect(selection.state.isSelecting == !fromSheet)
  }

  @Test("the answer for a code that comes after the selection was left hides nothing")
  func codeAnsweredAfterExit() async {
    rig.isHiddenCodeSet.stub(true)
    let gate = TestGate()
    rig.matchHiddenCode.stub(answer: { _ in
      try? await gate.wait()
      return true
    })
    let selection = rig.selection()
    selection.onLongPress(row("a"))
    selection.onAction(.hide)
    await selection.idle()
    selection.onCode(SelectionTestRig.code)

    selection.exit()
    await selection.idle()

    #expect(writes.isEmpty)
  }

  @Test("Hide with no code set asks for one after the PIN, and hides nothing yet")
  func hideWithoutCodeAsksForOne() async {
    let selection = rig.selection()
    selection.onLongPress(row("a"))

    selection.onAction(.hide)
    #expect(await PinStepUpTesting.pass(selection.stepUp))
    #expect(await PinStepUpTesting.wait(until: { selection.state.awaitingNewCode }))

    #expect(selection.state.hasDialog)
    #expect(writes.isEmpty)
    #expect(rig.setHiddenCode.calls.isEmpty)
  }

  @Test("a new code that is valid and repeated is saved with the first hide, then ends the mode")
  func newCodeSavedWithTheHide() async {
    let selection = await selectionAwaitingNewCode(["a", "b"])

    selection.onNewCode("4829", repeat: "4829")
    await selection.idle()

    #expect(rig.setHiddenCode.calls == [.init(code: "4829", hide: ["a", "b"])])
    #expect(selection.state == ConversationSelectionState())
  }

  @Test("a new code that is too short or not a code is refused as invalid, and nothing is saved")
  func newCodeInvalid() async {
    let selection = await selectionAwaitingNewCode(["a"])

    selection.onNewCode("12", repeat: "12")
    #expect(selection.state.newCodeError == .invalid)
    selection.onNewCode("12a4", repeat: "12a4")
    #expect(selection.state.newCodeError == .invalid)
    await selection.idle()

    #expect(rig.setHiddenCode.calls.isEmpty)
    #expect(selection.state.awaitingNewCode)
  }

  @Test("a second entry that differs is a mismatch, and a later right pair still saves")
  func newCodeMismatch() async {
    let selection = await selectionAwaitingNewCode(["a"])

    selection.onNewCode("4829", repeat: "4830")
    #expect(selection.state.newCodeError == .mismatch)
    #expect(rig.setHiddenCode.calls.isEmpty)

    selection.onNewCode("4829", repeat: "4829")
    await selection.idle()
    #expect(rig.setHiddenCode.calls.count == 1)
  }

  @Test("a save that fails says so and leaves the sheet up for another try")
  func newCodeSaveFails() async {
    rig.setHiddenCode.stub(throwing: AppError.generalError())
    let selection = await selectionAwaitingNewCode(["a"])

    selection.onNewCode("4829", repeat: "4829")
    await selection.idle()

    #expect(selection.state.newCodeError == .failed)
    #expect(selection.state.awaitingNewCode)

    rig.setHiddenCode.stub(())
    selection.onNewCode("4829", repeat: "4829")
    await selection.idle()
    #expect(selection.state == ConversationSelectionState())
  }

  @Test("a second save while one runs is dropped")
  func saveRunsOnce() async {
    let selection = await selectionAwaitingNewCode(["a"])

    selection.onNewCode("4829", repeat: "4829")
    selection.onNewCode("4829", repeat: "4829")
    await selection.idle()

    #expect(rig.setHiddenCode.calls.count == 1)
  }

  @Test("a code asked while none is set takes the PIN and a new code first, then runs the action")
  func askCodeWithoutCode() async {
    let selection = rig.selection()
    var ran = 0

    selection.askCode { ran += 1 }
    #expect(await PinStepUpTesting.pass(selection.stepUp))
    #expect(await PinStepUpTesting.wait(until: { selection.state.awaitingNewCode }))
    #expect(!selection.state.awaitingCode)
    #expect(ran == 0)

    selection.onNewCode("4829", repeat: "4829")
    await selection.idle()

    #expect(rig.setHiddenCode.calls == [.init(code: "4829", hide: [])])
    #expect(ran == 1)
  }

  @Test("a dismissed new code does not leave its action for the next hide")
  func dismissedNewCodeDropsItsAction() async {
    let selection = rig.selection()
    var ran = 0
    selection.askCode { ran += 1 }
    _ = await PinStepUpTesting.pass(selection.stepUp)
    _ = await PinStepUpTesting.wait(until: { selection.state.awaitingNewCode })
    selection.onNewCodeDismissed()

    selection.onLongPress(row("a"))
    selection.onAction(.hide)
    _ = await PinStepUpTesting.pass(selection.stepUp)
    _ = await PinStepUpTesting.wait(until: { selection.state.awaitingNewCode })
    selection.onNewCode("4829", repeat: "4829")
    await selection.idle()

    #expect(rig.setHiddenCode.calls == [.init(code: "4829", hide: ["a"])])
    #expect(ran == 0)
  }

  @Test("a dismissed new code sheet sets no code and hides nothing, and the selection stays")
  func newCodeDismissed() async {
    let selection = await selectionAwaitingNewCode(["a"])

    selection.onNewCodeDismissed()
    selection.onNewCode("4829", repeat: "4829")
    await selection.idle()

    #expect(!selection.state.awaitingNewCode)
    #expect(selection.state.newCodeError == nil)
    #expect(selection.state.selectedIds == ["a"])
    #expect(rig.setHiddenCode.calls.isEmpty)
    #expect(writes.isEmpty)
  }

  // MARK: One row from a recent contact's sheet

  @Test("one action from a sheet does not enter selection mode, and runs the same rules")
  func actOnFromSheet() async {
    let selection = rig.selection()

    selection.actOn(row("a"), .delete)

    #expect(!selection.state.isSelecting)
    #expect(selection.state.fromSheet)
    #expect(selection.state.pendingConfirmation == .delete)

    selection.onConfirm()
    await selection.idle()
    #expect(rig.deleteConversation.calls.map(\.conversationId) == ["a"])
    #expect(selection.state == ConversationSelectionState())
  }

  @Test("a dismissed confirmation from a sheet drops the one row at once")
  func sheetConfirmationDismissed() {
    let selection = rig.selection()
    selection.actOn(row("a"), .delete)

    selection.onDismissConfirm()

    #expect(selection.state == ConversationSelectionState())
  }

  @Test("a row selected by long press after a sheet starts a selection of its own")
  func longPressAfterSheet() {
    let selection = rig.selection()
    selection.actOn(row("a"), .mute)

    selection.onLongPress(row("b"))

    #expect(selection.state.selectedIds == ["b"])
    #expect(!selection.state.fromSheet)
  }

  // MARK: Helpers

  /// A selection of `ids` with Hide asked, the PIN passed and the sheet for a new code up.
  private func selectionAwaitingNewCode(_ ids: [String]) async -> ConversationSelection {
    let selection = rig.selection()
    selection.selectAll(ids.map { row($0) })
    selection.onAction(.hide)
    _ = await PinStepUpTesting.pass(selection.stepUp)
    _ = await PinStepUpTesting.wait(until: { selection.state.awaitingNewCode })
    return selection
  }
}
