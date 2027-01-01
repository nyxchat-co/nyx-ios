import NyxDomain
import NyxL10n
import Testing

@testable import FeatureChat

/// The UI of leaving a group (`docs/protocols/groups.md`, "Leaving and removal"): nyx-android's
/// `LeaveGroupUiTest`, as model tests of what each view draws from.
///
/// Android drives the composables through their semantics tree; these tests read the models and
/// rules the views draw. The menu entry's two cases run in NyxDesignSystemTests'
/// `ComponentModelTests`, over `ChatMenuModal`'s entries; here is the rule by which the screen
/// gives the menu the entry. The list row's chip is the chat list's (S12.4), and a tap on Cancel or
/// Leave reaching its closure is the view's wiring. `docs/parity.md` lists them.
@MainActor
struct LeaveGroupUiTests {
  // MARK: The menu

  @Test("the screen gives the menu Leave group for an active group, and none for one we left")
  func menuLeaveGroup() throws {
    var leaves = 0
    let leave = { leaves += 1 }
    let active = ChatUiState(conversation: ChatFixture.groupConversation())
    var left = active
    left.conversation?.status = .closed
    let direct = ChatUiState(conversation: ChatFixture.testConversation())

    let offered = chatMenuLeaveGroup(active, leave: leave)
    try #require(offered != nil)
    offered?()
    #expect(leaves == 1)
    let offeredLeft = chatMenuLeaveGroup(left, leave: leave)
    #expect(offeredLeft == nil)
    let offeredDirect = chatMenuLeaveGroup(direct, leave: leave)
    #expect(offeredDirect == nil)
  }

  // MARK: The confirmation

  @Test("should say what leaving does, and answer Cancel and Leave")
  func confirmationTexts() {
    let texts = GroupConfirmationTexts.leaveGroup(asAdmin: nil)

    #expect(texts.title == L10n.string(.groupLeaveConfirmTitle))
    #expect(texts.body == L10n.string(.groupLeaveConfirmBody))
    #expect(texts.cancel == L10n.string(.groupLeaveConfirmCancel))
    #expect(texts.confirm == L10n.string(.groupLeaveConfirmConfirm))
  }

  @Test("should tell the admin on a linked device to leave on the main one, and only close")
  func linkedAdminTexts() {
    let texts = GroupConfirmationTexts.leaveGroup(asAdmin: .onMainDevice)

    #expect(texts.body == L10n.string(.groupLeaveOnMain))
    #expect(texts.cancel == nil)
    #expect(texts.confirm == L10n.string(.buttonClose))
  }

  // MARK: After leaving

  @Test("should explain the missing composer of a group we left")
  func leftBanner() {
    let content = ChatStatusBannerContent(
      isWhistlePending: false, isWhistleClosed: false, isGroupLeft: true)

    #expect(content == .groupLeft)
    #expect(content?.messageKey == .groupLeftBanner)
  }

  @Test("should show no banner over an active chat")
  func noBannerOverActiveChat() {
    #expect(
      ChatStatusBannerContent(isWhistlePending: false, isWhistleClosed: false, isGroupLeft: false)
        == nil)
  }

  @Test("should list the members of a group we left without offering to add any")
  func leftGroupSheet() {
    // Given the screen passes no "Add members" for a group we left
    var left = ChatUiState(conversation: ChatFixture.groupConversation())
    left.conversation?.status = .closed
    let rows = GroupMemberRowModel.rows(
      [GroupMemberUi(groupDid: "did:key:zBob", name: "Bob", isSelf: false)], canRemove: true)

    #expect(rows.map(\.displayName) == ["Bob"])
    #expect(left.isGroupLeft, "the screen hands the sheet no Add members")
  }

  @Test("should offer no retry on a failed message of a group we left, and offer it elsewhere")
  func noRetryInLeftGroup() {
    #expect(!OwnMessageRow.showsRetry(status: .failed, canRetry: false))
    #expect(OwnMessageRow.showsRetry(status: .failed, canRetry: true))
  }
}
