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

  init(_ finding: DeviceIntegrity.Finding, exitOnly: Bool) {
    self.exitOnly = exitOnly
    (titleKey, messageKey) =
      switch finding {
      case .rooted:
        exitOnly
          ? (.securityTitlePhoneBlocked, .securityMsgPhoneBlocked)
          : (.securityTitlePhoneRooted, .securityMsgPhoneRooted)
      case .appChanged: (.securityTitleAppChanged, .securityMsgAppChanged)
      case .injectedTool: (.securityTitleInjectedTool, .securityMsgInjectedTool)
      case .debugger: (.securityTitleDebugger, .securityMsgDebugger)
      case .unknownSource: (.securityTitleUnknownSource, .securityMsgUnknownSource)
      case .testBuild: (.securityTitleTestBuild, .securityMsgTestBuild)
      case .emulator: (.securityTitleEmulator, .securityMsgEmulator)
      }
  }
}

/// Tells the user what is not safe about the phone or this copy of the app, in the app's bottom
/// window. A high or critical warning stays up and offers only "Exit App" (`onExitApp`); an iOS app
/// cannot quit itself, so the composition root passes nil and that warning has no button. Any other
/// one can be accepted or dismissed.
public struct SecurityWarningDialog: View {
  let securityState: DeviceIntegrity
  let finding: DeviceIntegrity.Finding
  let onAcknowledge: () -> Void
  let onDismiss: () -> Void
  let onExitApp: (() -> Void)?

  public init(
    securityState: DeviceIntegrity,
    finding: DeviceIntegrity.Finding,
    onAcknowledge: @escaping () -> Void,
    onDismiss: @escaping () -> Void,
    onExitApp: (() -> Void)?
  ) {
    self.securityState = securityState
    self.finding = finding
    self.onAcknowledge = onAcknowledge
    self.onDismiss = onDismiss
    self.onExitApp = onExitApp
  }

  public var body: some View {
    let content = SecurityWarningContent(finding, exitOnly: securityState.threatLevel >= .high)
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
      finding: .rooted,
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
      finding: .appChanged,
      onAcknowledge: {}, onDismiss: {}, onExitApp: {})
  }
  .nyxTheme()
}
