import NyxDomain
import NyxL10n
import SwiftUI

/// The group invitation: a bottom sheet with the group's avatar
/// over the group's name, the invitation's title, its subtitle, the hint that the
/// members will see the user once they join, the error of a failed join, and Ignore beside Join.
///
/// While the join runs (`isLoading`) Join takes no taps and Ignore looks disabled, though a tap on
/// it still calls `onIgnore`, as on Android. A tap on the dimmed screen, a swipe down or VoiceOver's
/// escape gesture calls `onDismiss` at any time, which only hides the sheet: Ignore stays the
/// explicit decline (`InvitationModalActions`).
///
/// It draws over the whole screen, so a screen places it above its content. Android blurs the
/// screen behind it when the caller passes a `HazeState`; this view draws no blur.
public struct GroupInviteModal: View {
  let inviterName: String
  let groupName: String
  let groupId: String
  let isLoading: Bool
  let error: L10nKey?
  let onIgnore: () -> Void
  let onDismiss: () -> Void
  let onJoin: () -> Void

  /// - Parameter error: the key of the error to show, or nil; resolved here, so it follows the
  ///   app's language.
  public init(
    inviterName: String,
    groupName: String,
    groupId: String,
    isLoading: Bool,
    error: L10nKey?,
    onIgnore: @escaping () -> Void,
    onDismiss: @escaping () -> Void,
    onJoin: @escaping () -> Void
  ) {
    self.inviterName = inviterName
    self.groupName = groupName
    self.groupId = groupId
    self.isLoading = isLoading
    self.error = error
    self.onIgnore = onIgnore
    self.onDismiss = onDismiss
    self.onJoin = onJoin
  }

  /// The name the field shows: `groupName`, or "Unnamed group" when it is blank, Kotlin's
  /// `ifBlank`.
  static func groupLabel(_ groupName: String) -> String {
    KotlinText.isBlank(groupName) ? L10n.string(.groupUnnamed) : groupName
  }

  var actions: InvitationModalActions {
    InvitationModalActions(
      isLoading: isLoading, holdsDismissWhileLoading: false, onIgnore: onIgnore, onAccept: onJoin,
      onDismiss: onDismiss)
  }

  public var body: some View {
    InvitationSheet(
      avatarName: Self.groupLabel(groupName),
      avatarSeed: groupId,
      field: Self.groupLabel(groupName),
      fieldLineLimit: 2,
      title: L10n.string(.groupInviteTitle, inviterName),
      description: L10n.string(.groupInviteSubtitle),
      hint: L10n.string(.groupInviteMemberHint),
      note: nil,
      error: error.map { L10n.string($0) },
      ignoreLabel: L10n.string(.groupInviteIgnore),
      acceptLabel: L10n.string(.groupInviteJoin),
      actions: actions
    )
  }
}

#Preview("GroupInviteModal") {
  ZStack {
    NyxPalette.dark.background.color.ignoresSafeArea()
    GroupInviteModal(
      inviterName: "Ana", groupName: "Book club", groupId: "group-1", isLoading: false,
      error: nil, onIgnore: {}, onDismiss: {}, onJoin: {})
  }
  .nyxTheme()
}
