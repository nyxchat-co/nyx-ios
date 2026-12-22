import NyxL10n
import SwiftUI

/// Warns before a directory link leaves the app.
///
/// A policy page or a website belongs to the organisation, not to Nyx. Opening one hands that
/// organisation's own server, and everyone on the path to it, the source's IP address at a moment
/// that correlates precisely with reading about them. Nyx cannot hide that, so it says so first
/// and lets the source decide. The URL is shown in full: it is public directory data, and a source
/// deciding whether to expose their address deserves to see where to.
///
/// Only Open calls `onConfirm`. Cancel, a tap on the dimmed screen and VoiceOver's escape gesture
/// (Android's back press) call `onDismiss`: tapping outside can only ever mean "stay in the app",
/// never "open the link". It draws over the whole screen, so a screen places it above its
/// content.
public struct ExternalLinkConfirmationModal: View {
  let url: String
  let onConfirm: () -> Void
  let onDismiss: () -> Void

  public init(url: String, onConfirm: @escaping () -> Void, onDismiss: @escaping () -> Void) {
    self.url = url
    self.onConfirm = onConfirm
    self.onDismiss = onDismiss
  }

  public var body: some View {
    WhistleConfirmationDialog(
      title: L10n.string(.whistlesExternalLinkTitle),
      titleIsHeading: false,
      message: L10n.string(.whistlesExternalLinkBody, url),
      // Staying is the safe answer, so it gets the quieter button on the leading side and the
      // confirmation is the one the user has to reach for.
      cancelText: L10n.string(.whistlesExternalLinkCancel),
      confirmText: L10n.string(.whistlesExternalLinkConfirm),
      onConfirm: onConfirm,
      onDismiss: onDismiss
    )
  }
}

#Preview("ExternalLinkConfirmationModal") {
  ExternalLinkConfirmationModal(url: "https://example.org/policy", onConfirm: {}, onDismiss: {})
    .background(NyxPalette.dark.background)
    .nyxTheme()
}
