import NyxDesignSystem
import SwiftUI

/// Confirms removing `memberName` from a group we administer (`docs/protocols/groups.md`, "Leaving and
/// removal").
///
/// Removing tells every member, the removed one included, and cannot be undone from this device:
/// only a new invite brings the member back. So it asks first, naming the member, and says what
/// ends. Drawn as the leave confirmation is: the scrim dismisses, and keeping the member is the
/// quieter button on the left. The sheet is a modal titled by its question; VoiceOver keeps to it,
/// so the scrim, which Android labels with Cancel, is not read. With `missesSomeone`, an admin who
/// was handed the group is told that a member on an old version may not learn of the removal.
struct RemoveGroupMemberConfirmationModal: View {
  let memberName: String
  var missesSomeone = false
  let onConfirm: () -> Void
  let onDismiss: () -> Void

  var body: some View {
    GroupConfirmationModal(
      texts: .removeMember(memberName, missesSomeone: missesSomeone), onConfirm: onConfirm,
      onDismiss: onDismiss)
  }
}

#Preview("RemoveGroupMemberConfirmationModal") {
  ZStack {
    NyxPalette.dark.background.color.ignoresSafeArea()
    RemoveGroupMemberConfirmationModal(memberName: "Bob", onConfirm: {}, onDismiss: {})
  }
  .nyxTheme()
}
