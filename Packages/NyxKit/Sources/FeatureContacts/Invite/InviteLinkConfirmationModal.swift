import NyxDesignSystem
import NyxL10n
import SwiftUI

/// "Add <name>?" for an invite link opened from outside: nyx-android's
/// `ui/invite/InviteLinkConfirmationModal.kt`. Nothing has gone to the mediator when it shows: Add
/// starts the same flow as scanning the code, Cancel forgets the link. Only Add says yes; Cancel, a
/// tap on the scrim and VoiceOver's escape gesture say no, so a stray tap cannot answer it.
///
/// The name is the inviter's, as their code carries it, cleaned for display. It is set inside a
/// first-strong isolate (`BidiIsolate`) and the title keeps to two lines, so a name in another
/// direction cannot reorder the words around it or fill the sheet. It draws over the whole
/// screen, so a screen places it above its content.
public struct InviteLinkConfirmationModal: View {
  let name: String
  let onConfirm: () -> Void
  let onDismiss: () -> Void

  @Environment(\.nyxTheme) private var theme

  public init(name: String, onConfirm: @escaping () -> Void, onDismiss: @escaping () -> Void) {
    self.name = name
    self.onConfirm = onConfirm
    self.onDismiss = onDismiss
  }

  /// The title: "Add <name>?" with the name isolated.
  static func title(for name: String) -> String {
    L10n.string(.inviteLinkConfirmTitle, BidiIsolate.wrap(name))
  }

  public var body: some View {
    let scheme = theme.colorScheme
    WhistleConfirmationDialog(
      cancelText: L10n.string(.inviteModalCancel),
      confirmText: L10n.string(.inviteLinkConfirmAdd),
      onConfirm: onConfirm,
      onDismiss: onDismiss
    ) {
      Text(Self.title(for: name))
        .nyxTextStyleInLineBox(NyxTypography.titleLarge)
        .foregroundStyle(scheme.onSurface)
        .multilineTextAlignment(.center)
        .lineLimit(2)
        .truncationMode(.tail)
        .accessibilityAddTraits(.isHeader)
      Text(L10n.string(.inviteLinkConfirmBody))
        .nyxTextStyleInLineBox(NyxTypography.bodyMedium)
        .foregroundStyle(scheme.onSurface.copy(alpha: WhistleDefaults.secondaryAlpha))
        .multilineTextAlignment(.center)
        .frame(maxWidth: .infinity)
    }
  }
}
