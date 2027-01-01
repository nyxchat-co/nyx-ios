import NyxDesignSystem
import NyxDomain
import SwiftUI

/// Confirms leaving a group (`docs/protocols/groups.md`, "Leaving and removal").
///
/// Leaving tells every other member and cannot be undone from this device: only a new invite brings
/// the user back. So it asks first, and says what stays (the history, on this device) and what
/// ends (the group's messages). The admin is also asked who takes over ("Handing the group over"):
/// `asAdmin` lists who can, or says that nobody can. On a linked device it says to leave on the main
/// device, and offers nothing but closing. Drawn as the close-whistle confirmation is, the other
/// question of this kind: the scrim dismisses, and staying is the quieter button on the left.
struct LeaveGroupConfirmationModal: View {
  let asAdmin: LeaveAsAdmin?
  let onSuccessorChosen: (String) -> Void
  let onConfirm: () -> Void
  let onDismiss: () -> Void

  var body: some View {
    GroupConfirmationModal(
      texts: .leaveGroup(asAdmin: asAdmin), successors: asAdmin?.choice,
      onSuccessorChosen: onSuccessorChosen,
      onConfirm: asAdmin == .onMainDevice ? onDismiss : onConfirm, onDismiss: onDismiss)
  }
}

#Preview("LeaveGroupConfirmationModal") {
  ZStack {
    NyxPalette.dark.background.color.ignoresSafeArea()
    LeaveGroupConfirmationModal(
      asAdmin: .choose(
        SuccessorChoice(
          candidates: [SuccessorCandidate(groupDid: "did:peer:alice", name: "Alice")],
          chosen: "did:peer:alice", someNotListed: true)),
      onSuccessorChosen: { _ in }, onConfirm: {}, onDismiss: {})
  }
  .nyxTheme()
}
