import NyxL10n
import Testing

@testable import FeatureGroups

/// The add-members picker row for somebody who cannot be invited (`docs/protocols/groups.md`,
/// "Ponovni poziv"): a current member, somebody with an invite waiting, and somebody the group's
/// creator removed, each inert and labelled with why, while anybody else stays a toggle.
/// nyx-android's `SelectableMemberRowUiTest`, as model tests of what the row draws from.
///
/// Android reads the row's semantics; these read `SelectableMemberRowModel`, which the row draws:
/// `isEnabled` is the button's `.disabled`, `selectionState` its `accessibilityValue`. A tap on a
/// pickable row reaching `onToggle` is the button's wiring; `docs/parity.md` lists it.
struct SelectableMemberRowUiTests {
  @Test(
    "should explain that only the creator can invite back a member they removed, and stay inert")
  func removedByCreator() {
    let model = SelectableMemberRowModel(name: "Bob", isSelected: false, removedByCreator: true)

    #expect(model.unavailableLabel == L10n.string(.groupMembersPickerRemovedByCreator))
    #expect(!model.isEnabled)
    #expect(model.selectionState == L10n.string(.groupMembersPickerRemovedByCreator))
  }

  @Test("should label a current member as in the group, ahead of the removal")
  func inGroupAheadOfRemoval() {
    let model = SelectableMemberRowModel(
      name: "Bob", isSelected: false, alreadyInGroup: true, removedByCreator: true)

    #expect(model.unavailableLabel == L10n.string(.groupMembersPickerAlreadyInGroup))
    #expect(model.unavailableLabel != L10n.string(.groupMembersPickerRemovedByCreator))
    #expect(!model.isEnabled)
  }

  @Test("should show a removed contact with a pending invite as inert, as the removal")
  func removedWithPendingInvite() {
    let model = SelectableMemberRowModel(
      name: "Bob", isSelected: false, alreadyInvited: true, removedByCreator: true)

    #expect(model.unavailableLabel == L10n.string(.groupMembersPickerRemovedByCreator))
    #expect(!model.isEnabled)
    #expect(model.selectionState == L10n.string(.groupMembersPickerRemovedByCreator))
  }

  @Test("should keep a pending invite labelled and selectable")
  func pendingInviteSelectable() {
    let model = SelectableMemberRowModel(name: "Bob", isSelected: false, alreadyInvited: true)

    #expect(model.unavailableLabel == L10n.string(.groupMembersPickerAlreadyInvited))
    #expect(model.isEnabled)
  }

  @Test("should leave a member who left pickable, with no label")
  func leftMemberPickable() {
    let model = SelectableMemberRowModel(name: "Bob", isSelected: false)

    #expect(model.isEnabled)
    #expect(model.unavailableLabel == nil)
    #expect(model.selectionLabel == L10n.string(.groupMembersPickerSelect, "Bob"))
  }
}
