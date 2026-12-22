import NyxL10n
import SwiftUI

/// Confirms closing a whistle.
///
/// Closing is not reversible and it tells the other side, which is why it asks rather than acting
/// on the menu tap. The same bottom sheet as `DeleteConfirmationModal`, drawn from theme tokens
/// alone, as Android's has no Figma frame behind it: the title, the body, and Cancel and Close
/// side by side.
///
/// Only Close calls `onConfirm`. Cancel, a tap on the dimmed screen and VoiceOver's escape gesture
/// (Android's back press) call `onDismiss`: Android turns the dialog's own outside tap off, but
/// its scrim fills the window and dismisses on a tap, so a tap outside can only ever mean "keep
/// the whistle open". It draws over the whole screen, so a screen places it above its content.
public struct CloseWhistleConfirmationModal: View {
  let onConfirm: () -> Void
  let onDismiss: () -> Void

  public init(onConfirm: @escaping () -> Void, onDismiss: @escaping () -> Void) {
    self.onConfirm = onConfirm
    self.onDismiss = onDismiss
  }

  public var body: some View {
    WhistleConfirmationDialog(
      title: L10n.string(.whistlesCloseConfirmTitle),
      titleIsHeading: true,
      message: L10n.string(.whistlesCloseConfirmBody),
      cancelText: L10n.string(.whistlesCloseConfirmCancel),
      confirmText: L10n.string(.whistlesCloseConfirmConfirm),
      onConfirm: onConfirm,
      onDismiss: onDismiss
    )
  }
}

/// What can answer a whistle confirmation, and which answer each gives: only the confirm button
/// says yes, and only while it is enabled; the cancel button, a tap on the scrim and VoiceOver's
/// escape gesture say no.
enum WhistleConfirmationInput: CaseIterable, Sendable {
  case confirmButton
  case cancelButton
  case scrimTap
  case escape

  /// An answer to a confirmation.
  enum Answer: Sendable {
    case confirm
    case dismiss
  }

  /// Whether the input confirms, rather than dismisses.
  var confirms: Bool { self == .confirmButton }

  /// What the input answers while the confirm button is `confirmEnabled`: nil for the confirm
  /// button while it is disabled, which answers nothing.
  func answer(confirmEnabled: Bool) -> Answer? {
    guard confirms else { return .dismiss }
    return confirmEnabled ? .confirm : nil
  }
}

/// The bottom sheet of a question asked before something leaves the app, which nyx-android draws
/// alike wherever it asks: `CloseWhistleConfirmationModal`, `ExternalLinkConfirmationModal`, the
/// export confirmation (`ExportConfirmationContent`) and the whistle attachment warnings
/// (`WhistleAttachmentWarningContent`).
///
/// A scrim of the background at `WhistleDefaults.scrimAlpha`; on the `surface` panel, bordered in
/// `onSurface` at `WhistleDefaults.borderAlpha`, the sheet's own lines, then the quieter cancel
/// button beside the confirming one, each half the row and at least `minTouchTarget` tall. Only
/// the confirm button says yes, and only while `confirmEnabled`; the cancel button, a tap on the
/// scrim and VoiceOver's escape gesture (Android's back press) say no.
public struct WhistleConfirmationDialog<Lines: View>: View {
  let cancelText: String
  let confirmText: String
  let confirmEnabled: Bool
  let onConfirm: () -> Void
  let onDismiss: () -> Void
  let lines: Lines

  @Environment(\.nyxTheme) private var theme

  public init(
    cancelText: String,
    confirmText: String,
    confirmEnabled: Bool = true,
    onConfirm: @escaping () -> Void,
    onDismiss: @escaping () -> Void,
    @ViewBuilder lines: () -> Lines
  ) {
    self.cancelText = cancelText
    self.confirmText = confirmText
    self.confirmEnabled = confirmEnabled
    self.onConfirm = onConfirm
    self.onDismiss = onDismiss
    self.lines = lines()
  }

  public var body: some View {
    let scheme = theme.colorScheme
    let onScrimTap = { answer(.scrimTap) }
    let onEscape = { answer(.escape) }
    BottomDialog(
      scrimColor: scheme.background.copy(alpha: WhistleDefaults.scrimAlpha),
      sheetColor: scheme.surface,
      onScrimTap: onScrimTap,
      onEscape: onEscape,
      borderColor: scheme.onSurface.copy(alpha: WhistleDefaults.borderAlpha)
    ) {
      VStack(spacing: NyxDimensions.sectionGap) {
        VStack(spacing: NyxDimensions.textGap) { lines }
        ModalButtons(
          primary: confirmText, enabled: confirmEnabled, onPrimary: { answer(.confirmButton) },
          cancel: cancelText, onCancel: { answer(.cancelButton) })
      }
      .frame(maxWidth: .infinity)
      .padding(.horizontal, NyxDimensions.contentPaddingHorizontal)
      .padding(.vertical, NyxDimensions.paddingXLarge)
    }
  }

  private func answer(_ input: WhistleConfirmationInput) {
    switch input.answer(confirmEnabled: confirmEnabled) {
    case .confirm: onConfirm()
    case .dismiss: onDismiss()
    case nil: break
    }
  }
}

extension WhistleConfirmationDialog where Lines == WhistleConfirmationMessage {
  /// The dialog of `CloseWhistleConfirmationModal` and `ExternalLinkConfirmationModal`: `title`
  /// in `titleLarge` over `message` in `bodyMedium`, centred.
  init(
    title: String,
    titleIsHeading: Bool,
    message: String,
    cancelText: String,
    confirmText: String,
    onConfirm: @escaping () -> Void,
    onDismiss: @escaping () -> Void
  ) {
    self.init(
      cancelText: cancelText, confirmText: confirmText, onConfirm: onConfirm, onDismiss: onDismiss
    ) {
      WhistleConfirmationMessage(title: title, titleIsHeading: titleIsHeading, message: message)
    }
  }
}

/// The lines of a whistle confirmation: the title in `titleLarge`, then the message in
/// `bodyMedium` at `WhistleDefaults.secondaryAlpha`, centred.
struct WhistleConfirmationMessage: View {
  let title: String
  /// Whether VoiceOver reads the title as a heading, as the close confirmation marks it.
  let titleIsHeading: Bool
  let message: String

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    let scheme = theme.colorScheme
    Text(title)
      .nyxTextStyleInLineBox(NyxTypography.titleLarge)
      .foregroundStyle(scheme.onSurface)
      .multilineTextAlignment(.center)
      .accessibilityAddTraits(titleIsHeading ? .isHeader : [])
    Text(message)
      .nyxTextStyleInLineBox(NyxTypography.bodyMedium)
      .foregroundStyle(scheme.onSurface.copy(alpha: WhistleDefaults.secondaryAlpha))
      .multilineTextAlignment(.center)
      .frame(maxWidth: .infinity)
  }
}

#Preview("CloseWhistleConfirmationModal") {
  CloseWhistleConfirmationModal(onConfirm: {}, onDismiss: {})
    .background(NyxPalette.dark.background)
    .nyxTheme()
}
