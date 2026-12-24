import NyxL10n
import SwiftUI

/// The connection invitation: a bottom sheet with the inviter's
/// avatar over their name, the invitation's title and description, the error of
/// a failed accept, and Ignore beside Accept.
///
/// While the accept runs (`isLoading`) Accept takes no taps and Ignore looks disabled, though a
/// tap on it still calls `onIgnore`, as on Android; and the sheet stays up: a tap on the dimmed
/// screen or VoiceOver's escape gesture, which otherwise call `onIgnore`, do nothing, as the
/// accept's result belongs on this modal (`InvitationModalActions`).
///
/// It draws over the whole screen, so a screen places it above its content. Android blurs the
/// screen behind it when the caller passes a `HazeState`; this view draws no blur.
public struct AcceptInvitationModal: View {
  /// No chat exists yet, so the colour comes from an id this view makes for itself.
  @State private var avatarSeed = UUID().uuidString
  let contactName: String
  /// The note a word-code request came with, shown as plain text.
  let note: String?
  /// The request came to a one-time word code: the copy says so and asks to accept only a known
  /// person.
  let fromCode: Bool
  let isLoading: Bool
  let error: L10nKey?
  let onIgnore: () -> Void
  let onAccept: () -> Void

  /// - Parameter error: the key of the error to show, or nil; resolved here, so it follows the
  ///   app's language.
  public init(
    contactName: String,
    note: String? = nil,
    fromCode: Bool = false,
    isLoading: Bool,
    error: L10nKey?,
    onIgnore: @escaping () -> Void,
    onAccept: @escaping () -> Void
  ) {
    self.contactName = contactName
    self.note = note
    self.fromCode = fromCode
    self.isLoading = isLoading
    self.error = error
    self.onIgnore = onIgnore
    self.onAccept = onAccept
  }

  var actions: InvitationModalActions {
    InvitationModalActions(
      isLoading: isLoading, holdsDismissWhileLoading: true, onIgnore: onIgnore,
      onAccept: onAccept)
  }

  public var body: some View {
    InvitationSheet(
      avatarName: contactName,
      avatarSeed: avatarSeed,
      field: contactName,
      fieldLineLimit: nil,
      title: fromCode
        ? L10n.string(.acceptInvitationCodeTitle)
        : L10n.string(.acceptInvitationTitle, contactName),
      description: L10n.string(
        fromCode ? .acceptInvitationCodeDescription : .acceptInvitationDescription),
      hint: fromCode ? L10n.string(.acceptInvitationCodeFrom) : nil,
      note: note,
      error: error.map { L10n.string($0) },
      ignoreLabel: L10n.string(.acceptInvitationIgnore),
      acceptLabel: L10n.string(.acceptInvitationAccept),
      actions: actions
    )
  }
}

#Preview("AcceptInvitationModal") {
  ZStack {
    NyxPalette.dark.background.color.ignoresSafeArea()
    AcceptInvitationModal(
      contactName: "Ana Marić", isLoading: false, error: nil,
      onIgnore: {}, onAccept: {})
  }
  .nyxTheme()
}
