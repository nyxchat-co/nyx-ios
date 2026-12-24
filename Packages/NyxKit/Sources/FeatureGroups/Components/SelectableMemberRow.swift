import NyxDesignSystem
import NyxL10n
import SwiftUI

/// What a `SelectableMemberRow` says and whether it takes a tap: its labels by Android's
/// priorities, apart from the drawing.
struct SelectableMemberRowModel: Hashable {
  /// What the row says under the name: "Already in the group" wins over "Only the group's creator
  /// can invite them back", and that over "Already invited". Nil for a plain row.
  var unavailableLabel: String?
  /// Whether a tap picks the row: not for a member, nor for someone the creator removed. A row
  /// marked "Already invited" can be picked, to send the same invite again.
  var isEnabled: Bool
  /// What a tap does, spoken as the row's action: "Select <name>" or "Deselect <name>".
  var selectionLabel: String
  /// The row's spoken state: why it cannot be picked, or whether it is selected.
  var selectionState: String
  /// "Invite failed" under the name, for a row that can be picked and whose invite failed on the
  /// last attempt.
  var showsInviteFailed: Bool

  init(
    name: String,
    isSelected: Bool,
    inviteFailed: Bool = false,
    alreadyInvited: Bool = false,
    alreadyInGroup: Bool = false,
    removedByCreator: Bool = false
  ) {
    unavailableLabel =
      if alreadyInGroup {
        L10n.string(.groupMembersPickerAlreadyInGroup)
      } else if removedByCreator {
        L10n.string(.groupMembersPickerRemovedByCreator)
      } else if alreadyInvited {
        L10n.string(.groupMembersPickerAlreadyInvited)
      } else {
        nil
      }
    selectionLabel = L10n.string(
      isSelected ? .groupMembersPickerDeselect : .groupMembersPickerSelect, name)
    isEnabled = !alreadyInGroup && !removedByCreator
    let selectedState = L10n.string(
      isSelected ? .contentDescMemberSelected : .contentDescMemberNotSelected)
    selectionState = isEnabled ? selectedState : (unavailableLabel ?? selectedState)
    showsInviteFailed = unavailableLabel == nil && inviteFailed
  }
}

/// One selectable person in the group member picker: avatar, name, and a check indicator.
///
/// The whole row is the toggle target, so the hit area is the full width and at least
/// `minTouchTarget` tall.
///
/// `inviteFailed` marks someone whose invite failed on the last attempt. `alreadyInvited` marks
/// someone who already has a pending invite for this group: the row stays labelled and can be
/// picked, and confirming sends the same invite again. `alreadyInGroup` marks a
/// current member of this group, inert the same way and labelled as already in the group; it wins
/// over `alreadyInvited`. `removedByCreator` marks someone the group's creator removed, whom only
/// the creator may invite back: inert the same way, labelled with why; `alreadyInGroup` wins over
/// it, and it wins over `alreadyInvited`: the row can be picked exactly when `isPickable` says so.
struct SelectableMemberRow: View {
  let name: String
  /// The id of the person's direct chat, which colours the generated avatar.
  let seed: String
  let isSelected: Bool
  let onToggle: () -> Void
  var avatarUrl: String?
  var inviteFailed = false
  var alreadyInvited = false
  var alreadyInGroup = false
  var removedByCreator = false

  var body: some View {
    let model = SelectableMemberRowModel(
      name: name, isSelected: isSelected, inviteFailed: inviteFailed,
      alreadyInvited: alreadyInvited, alreadyInGroup: alreadyInGroup,
      removedByCreator: removedByCreator)

    SelectablePickerRow(
      name: name,
      caption: model.unavailableLabel
        ?? (model.showsInviteFailed ? L10n.string(.groupMembersPickerInviteFailed) : nil),
      captionIsError: model.showsInviteFailed,
      isSelected: isSelected,
      isEnabled: model.isEnabled,
      accessibilityState: model.selectionState,
      accessibilityAction: model.selectionLabel,
      onToggle: onToggle
    ) {
      AvatarImage(
        name: name, seed: seed, imageURL: avatarUrl.flatMap(URL.init(string:)),
        size: NyxDimensions.avatarSizeListItem,
        // The row already announces the person's name
        contentDescription: nil)
    }
  }
}

#Preview("SelectableMemberRow") {
  VStack(spacing: NyxDimensions.spacingXSmall) {
    SelectableMemberRow(name: "Alice", seed: "alice", isSelected: true, onToggle: {})
    SelectableMemberRow(name: "Bob", seed: "bob", isSelected: false, onToggle: {})
    SelectableMemberRow(
      name: "Carol", seed: "carol", isSelected: true, onToggle: {}, inviteFailed: true)
    SelectableMemberRow(
      name: "Dan", seed: "dan", isSelected: false, onToggle: {}, alreadyInvited: true)
    SelectableMemberRow(
      name: "Eve", seed: "eve", isSelected: false, onToggle: {}, alreadyInGroup: true)
    SelectableMemberRow(
      name: "Frank", seed: "frank", isSelected: false, onToggle: {}, removedByCreator: true)
  }
  .background(NyxPalette.dark.background.color)
  .nyxTheme()
}
