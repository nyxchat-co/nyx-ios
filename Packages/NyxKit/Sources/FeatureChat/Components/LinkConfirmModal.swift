import Foundation
import NyxDesignSystem
import NyxL10n
import SwiftUI

/// Asks before a link opens, in a whistle thread: nyx-android's `LinkConfirmModal`. There a link
/// can come from anyone who got hold of the thread, so nothing opens on a tap alone: the sheet
/// shows the whole address, with the host, which is the part that says where it goes, in bold.
/// Drawn as the other confirmations are: the scrim dismisses, and so does VoiceOver's escape.
///
/// `url` is what would open.
struct LinkConfirmModal: View {
  let url: String
  let onConfirm: () -> Void
  let onDismiss: () -> Void

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    BottomSheetModal(title: L10n.string(.chatLinkConfirmTitle), onDismiss: onDismiss) {
      VStack(spacing: NyxDimensions.sectionGap) {
        VStack(spacing: NyxDimensions.textGap) {
          Text(L10n.string(.chatLinkConfirmBody))
            .nyxTextStyle(NyxTypography.bodyMedium)
            .foregroundStyle(
              theme.colorScheme.onSurface.copy(alpha: GroupConfirmationModal.secondaryAlpha)
            )
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)

          Text(addressWithBoldHost(url))
            .nyxTextStyle(NyxTypography.bodyMedium)
            .foregroundStyle(theme.colorScheme.onSurface)
            .multilineTextAlignment(.center)
            .frame(maxWidth: .infinity)
            .accessibilityIdentifier(LinkConfirmModal.addressIdentifier)
        }

        ModalButtons(
          primary: L10n.string(.chatLinkConfirmOpen),
          primaryIdentifier: LinkConfirmModal.openIdentifier,
          onPrimary: onConfirm, cancel: L10n.string(.buttonCancel), onCancel: onDismiss)
      }
      .padding(.horizontal, NyxDimensions.spacingSmall)
    }
    .accessibilityElement(children: .contain)
    .accessibilityLabel(L10n.string(.chatLinkConfirmTitle))
  }

  static let addressIdentifier = "chat-link-confirm-address"
  static let openIdentifier = "chat-link-confirm-open"
}

/// `url` in full, exactly as it would open, with its host in bold: Android's
/// `addressWithBoldHost`. The host is the one the address really reaches
/// (`LinkDetector.hostRange`), shown as received, but for a host with non-ASCII characters, which
/// shows in its punycode form so a look-alike spelling shows as what it is.
func addressWithBoldHost(_ url: String) -> AttributedString {
  let (shown, host) = LinkDetector.displayUrl(url)
  var attributed = AttributedString(shown)
  if !host.isEmpty, let range = attributed.range(ofUtf16: host, in: shown) {
    attributed[range].inlinePresentationIntent = .stronglyEmphasized
  }
  return attributed
}
