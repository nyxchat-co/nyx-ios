import NyxDesignSystem
import SwiftUI

/// Confirms leaving a group (`docs/protocols/groups.md`, "Leaving and removal").
///
/// Leaving tells every other member and cannot be undone from this device: only a new invite brings
/// the user back. So it asks first, and says what stays (the history, on this device) and what
/// ends (the group's messages). Drawn as the close-whistle confirmation is, the other question of
/// this kind: the scrim dismisses, and staying is the quieter button on the left.
struct LeaveGroupConfirmationModal: View {
  let onConfirm: () -> Void
  let onDismiss: () -> Void

  var body: some View {
    GroupConfirmationModal(texts: .leaveGroup, onConfirm: onConfirm, onDismiss: onDismiss)
  }
}

#Preview("LeaveGroupConfirmationModal") {
  ZStack {
    NyxPalette.dark.background.color.ignoresSafeArea()
    LeaveGroupConfirmationModal(onConfirm: {}, onDismiss: {})
  }
  .nyxTheme()
}
