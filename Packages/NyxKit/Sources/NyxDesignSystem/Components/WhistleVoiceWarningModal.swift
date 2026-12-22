import NyxL10n
import SwiftUI

/// The warning shown the first time a voice note is started in any whistle: a voice can identify
/// the person even without their name.
///
/// "Write instead" is the primary button and calls `onWriteInstead`, which the screen answers by
/// focusing the composer's field. "Record anyway", a tap on the dimmed screen and VoiceOver's
/// escape gesture call `onRecordAnyway`: the press that raised the warning is over, so the dialog
/// only closes and the next press records.
public struct WhistleVoiceWarningModal: View {
  let onWriteInstead: () -> Void
  let onRecordAnyway: () -> Void

  public init(onWriteInstead: @escaping () -> Void, onRecordAnyway: @escaping () -> Void) {
    self.onWriteInstead = onWriteInstead
    self.onRecordAnyway = onRecordAnyway
  }

  public var body: some View {
    WhistleConfirmationDialog(
      cancelText: L10n.string(.whistlesVoiceRecordAnyway),
      confirmText: L10n.string(.whistlesVoiceWriteInstead),
      onConfirm: onWriteInstead,
      onDismiss: onRecordAnyway
    ) {
      WhistleConfirmationMessage(
        title: L10n.string(.whistlesVoiceWarningTitle), titleIsHeading: true,
        message: L10n.string(.whistlesVoiceWarningBody))
    }
  }
}

#Preview("WhistleVoiceWarningModal") {
  WhistleVoiceWarningModal(onWriteInstead: {}, onRecordAnyway: {})
    .background(NyxPalette.dark.background)
    .nyxTheme()
}
