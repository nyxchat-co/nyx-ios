import NyxDesignSystem
import NyxDomain
import NyxL10n
import Testing

@testable import FeatureChat

/// The UI of removing a member (`docs/protocols/groups.md`, "Leaving and removal"): nyx-android's
/// `RemoveGroupMemberUiTest`, as model tests of what each view draws from.
///
/// A tap on a row's remove action handing over that member's DID, a tap on Cancel or Remove
/// reaching its closure, and the confirmation announced by its question are the views' wiring; the
/// list row's Removed and Left chips are the chat list's (S12.4). `docs/parity.md` lists them.
struct RemoveGroupMemberUiTests {
  // MARK: The member sheet

  @Test(
    "should offer the removal on the rows the creator can remove, and hand over that member's DID")
  func removalOnRemovableRows() {
    let rows = GroupMemberRowModel.rows(
      [
        GroupMemberUi(groupDid: "did:key:zAlice", name: "Alice", isSelf: true),
        GroupMemberUi(groupDid: "did:key:zBob", name: "Bob", isSelf: false, canRemove: true),
      ],
      canRemove: true)

    let removable = rows.filter { $0.removeLabel != nil }
    #expect(removable.map(\.groupDid) == ["did:key:zBob"])
    #expect(removable.first?.removeLabel == L10n.string(.groupRemoveMemberAction, "Bob"))
    #expect(removable.first?.removeLabel?.contains("Bob") == true)
    // Our own row reads "You" and carries no removal
    #expect(rows.first?.displayName == L10n.string(.chatMessageSenderYou))
    #expect(rows.first?.removeLabel == nil)
  }

  @Test("should offer no removal to a member who did not create the group")
  func noRemovalForNonCreator() {
    let rows = GroupMemberRowModel.rows(
      [GroupMemberUi(groupDid: "did:key:zBob", name: "Bob", isSelf: false)], canRemove: true)

    #expect(rows.map(\.displayName) == ["Bob"])
    #expect(rows.allSatisfy { $0.removeLabel == nil })
  }

  // MARK: The confirmation

  @Test("warns an admin who was handed the group of members the removal does not reach")
  func missedRemoval() {
    var state = ChatUiState()
    state.memberPendingRemoval = GroupMemberUi(groupDid: "did:key:zBob", name: "Bob", isSelf: false)
    let cases: [(GroupAdmin, Bool)] = [
      (GroupAdmin(isUs: true, unable: ["did:key:zOld"], handedToUs: true), true),
      (GroupAdmin(isUs: true, unable: ["did:key:zBob"], handedToUs: true), false),
      (GroupAdmin(isUs: true, unable: ["did:key:zOld"]), false),
      (
        GroupAdmin(
          isUs: true, unable: ["did:key:zOld"], handedToUs: true, onMainDevice: false), false
      ),
    ]
    for (admin, misses) in cases {
      state.groupAdmin = admin
      #expect(state.removalMissesSomeone == misses)
    }

    let texts = GroupConfirmationTexts.removeMember("Bob", missesSomeone: true)
    #expect(texts.body.hasPrefix(L10n.string(.groupRemoveConfirmBody)))
    #expect(texts.body.hasSuffix(L10n.string(.groupRemoveConfirmOldMembers)))
  }

  @Test("should name the member, say what removing does, and answer Cancel and Remove")
  func confirmationTexts() {
    let texts = GroupConfirmationTexts.removeMember("Bob")

    #expect(texts.title == L10n.string(.groupRemoveConfirmTitle, "Bob"))
    #expect(texts.title.contains("Bob"))
    #expect(texts.body == L10n.string(.groupRemoveConfirmBody))
    #expect(texts.cancel == L10n.string(.groupRemoveConfirmCancel))
    #expect(texts.confirm == L10n.string(.groupRemoveConfirmConfirm))
  }

  // MARK: After the creator removed us

  @Test("should say we were removed in place of the composer of a group whose creator removed us")
  func removedBanner() {
    let content = ChatStatusBannerContent(
      isWhistlePending: false, isWhistleClosed: false, isGroupLeft: true, isGroupRemoved: true)

    #expect(content == .groupRemoved)
    #expect(content?.messageKey == .groupRemovedBanner)
    #expect(content?.messageKey != .groupLeftBanner)
  }

  // MARK: Deleting a group

  @Test(
    "should warn that deleting an active group leaves it first, and not a group we already left")
  func deleteConfirmationType() {
    #expect(DeleteConfirmationType(conversationType: .group, status: .active) == .activeGroup)
    #expect(DeleteConfirmationType(conversationType: .group, status: .closed) == .group)
    #expect(DeleteConfirmationType(conversationType: .direct, status: .active) == .chat)
  }
}
