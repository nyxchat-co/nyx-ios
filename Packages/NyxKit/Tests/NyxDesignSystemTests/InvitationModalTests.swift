import NyxDomain
import NyxL10n
import Testing

@testable import NyxDesignSystem

/// How often an invitation modal's callbacks were called.
@MainActor
private final class Taps {
  var ignores = 0
  var accepts = 0
  var dismisses = 0
}

/// What the controls of the invitation modals do (`AcceptInvitationModal.kt`,
/// `GroupInviteModal.kt`), through the decisions the views draw from.
@MainActor
struct InvitationModalTests {
  private func acceptModal(isLoading: Bool, taps: Taps) -> AcceptInvitationModal {
    AcceptInvitationModal(
      contactName: "Ana", isLoading: isLoading, error: nil,
      onIgnore: { taps.ignores += 1 }, onAccept: { taps.accepts += 1 })
  }

  private func groupModal(isLoading: Bool, taps: Taps) -> GroupInviteModal {
    GroupInviteModal(
      inviterName: "Ana", groupName: "Book club", groupId: "group-1", isLoading: isLoading,
      error: nil, onIgnore: { taps.ignores += 1 }, onDismiss: { taps.dismisses += 1 },
      onJoin: { taps.accepts += 1 })
  }

  @Test("the connection invitation's buttons, a tap outside and escape each do their part")
  func acceptModalIdle() {
    let taps = Taps()
    let actions = acceptModal(isLoading: false, taps: taps).actions

    #expect(actions.isAcceptEnabled)
    #expect(actions.isIgnoreEnabled)
    actions.accept()
    actions.ignore()
    actions.dismiss()

    #expect(taps.accepts == 1)
    #expect(taps.ignores == 2)
  }

  @Test("while the accept runs, Accept takes no tap and the modal stays up, though Ignore works")
  func acceptModalLoading() {
    let taps = Taps()
    let actions = acceptModal(isLoading: true, taps: taps).actions

    #expect(!actions.isAcceptEnabled)
    #expect(!actions.isIgnoreEnabled)
    actions.accept()
    actions.dismiss()
    #expect(taps.accepts == 0)
    #expect(taps.ignores == 0)

    actions.ignore()
    #expect(taps.ignores == 1)
  }

  @Test("while the join runs, Join takes no tap, and a tap outside dismisses without ignoring")
  func groupModalLoading() {
    let taps = Taps()
    let actions = groupModal(isLoading: true, taps: taps).actions

    #expect(!actions.isAcceptEnabled)
    #expect(!actions.isIgnoreEnabled)
    actions.accept()
    actions.dismiss()
    actions.ignore()

    #expect(taps.accepts == 0)
    #expect(taps.ignores == 1)
    #expect(taps.dismisses == 1)
  }

  @Test("the group invitation joins when idle")
  func groupModalIdle() {
    let taps = Taps()
    let actions = groupModal(isLoading: false, taps: taps).actions

    actions.accept()

    #expect(taps.accepts == 1)
    #expect(taps.ignores == 0)
  }

  @Test("a blank group name shows as unnamed, Kotlin's ifBlank")
  func groupLabel() {
    #expect(GroupInviteModal.groupLabel("Book club") == "Book club")
    #expect(GroupInviteModal.groupLabel("") == L10n.string(.groupUnnamed))
    #expect(GroupInviteModal.groupLabel(" \t") == L10n.string(.groupUnnamed))
  }

  @Test("each New Contact tab has its name")
  func contactFilterLabels() {
    #expect(ContactFilterButton.labelKey(.contacts) == .contactFilterContacts)
    #expect(ContactFilterButton.labelKey(.scanCode) == .contactFilterScanCode)
    #expect(ContactFilterButton.labelKey(.generateCode) == .contactFilterGenerateCode)
  }
}
