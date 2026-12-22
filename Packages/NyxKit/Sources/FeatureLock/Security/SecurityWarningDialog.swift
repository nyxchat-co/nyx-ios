import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI

/// What the security warning says about a device integrity finding.
struct SecurityWarningContent: Hashable {
  let titleKey: L10nKey
  let messageKey: L10nKey
  /// True for a high or critical threat: the warning cannot be dismissed and only a way out of
  /// the app is offered.
  let exitOnly: Bool

  init(_ integrity: DeviceIntegrity) {
    exitOnly = integrity.threatLevel >= .high
    switch (exitOnly, integrity.isRooted) {
    case (true, true):
      titleKey = .securityTitlePhoneBlocked
      messageKey = .securityMsgPhoneBlocked
    case (true, false):
      titleKey = .securityTitleAppChanged
      messageKey = .securityMsgAppChanged
    case (false, true):
      titleKey = .securityTitlePhoneUnsafe
      messageKey = .securityMsgPhoneRooted
    case (false, false):
      titleKey = .securityTitlePhoneUnsafe
      messageKey = .securityMsgAppWatched
    }
  }
}

/// Tells the user that the phone or this copy of the app is not safe, in the app's bottom window.
/// A high or critical finding stays up and offers only "Exit App" (`onExitApp`); an iOS app cannot
/// quit itself, so the composition root passes nil and that warning has no button. Any other
/// finding can be accepted or dismissed.
public struct SecurityWarningDialog: View {
  let securityState: DeviceIntegrity
  let onAcknowledge: () -> Void
  let onDismiss: () -> Void
  let onExitApp: (() -> Void)?

  public init(
    securityState: DeviceIntegrity,
    onAcknowledge: @escaping () -> Void,
    onDismiss: @escaping () -> Void,
    onExitApp: (() -> Void)?
  ) {
    self.securityState = securityState
    self.onAcknowledge = onAcknowledge
    self.onDismiss = onDismiss
    self.onExitApp = onExitApp
  }

  public var body: some View {
    let content = SecurityWarningContent(securityState)
    InfoModal(
      isVisible: true,
      title: L10n.string(content.titleKey),
      message: L10n.string(content.messageKey),
      primaryButtonText: primaryButtonText(content),
      onPrimaryClick: content.exitOnly ? (onExitApp ?? {}) : onAcknowledge,
      onDismiss: onDismiss,
      isDismissible: !content.exitOnly
    )
  }

  private func primaryButtonText(_ content: SecurityWarningContent) -> String? {
    if !content.exitOnly { return L10n.string(.buttonIUnderstand) }
    return onExitApp == nil ? nil : L10n.string(.buttonExitApp)
  }
}

#Preview("SecurityWarningDialog rooted") {
  ZStack {
    NyxPalette.dark.background.color.ignoresSafeArea()
    SecurityWarningDialog(
      securityState: DeviceIntegrity(isSecure: false, isRooted: true, threatLevel: .medium),
      onAcknowledge: {}, onDismiss: {}, onExitApp: {})
  }
  .nyxTheme()
}

#Preview("SecurityWarningDialog app changed") {
  ZStack {
    NyxPalette.dark.background.color.ignoresSafeArea()
    SecurityWarningDialog(
      securityState: DeviceIntegrity(
        isSecure: false, isCompromised: true, threatLevel: .critical),
      onAcknowledge: {}, onDismiss: {}, onExitApp: {})
  }
  .nyxTheme()
}
