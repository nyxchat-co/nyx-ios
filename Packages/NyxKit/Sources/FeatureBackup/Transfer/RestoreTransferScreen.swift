import FeatureContacts
import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI

/// Onboarding, after the PIN: the new phone's side of a phone-to-phone transfer, as nyx-android's
/// `RestoreTransferScreen`.
///
/// The code goes to the transfer, never to the contact invites that share the scanner: the screen
/// runs the camera of FeatureContacts with its own controller. Once the archive arrives the screen
/// is left by nothing but the end of the restore. `onHome` and `onWelcome` replace the back stack,
/// as Android's `navigateAndClearStack`.
public struct RestoreTransferScreen: View {
  @State private var viewModel: RestoreTransferViewModel
  @State private var camera: QrCameraController
  private let onHome: () -> Void
  private let onWelcome: () -> Void

  @Environment(\.nyxTheme) private var theme
  @Environment(\.scenePhase) private var scenePhase
  #if DEBUG
    @State private var pastedCode = ""
  #endif

  /// - Parameters:
  ///   - camera: the camera the screen scans with, `AVQrCodeCamera` in the app.
  public init(
    viewModel: RestoreTransferViewModel,
    camera: any QrCodeCamera,
    onHome: @escaping () -> Void,
    onWelcome: @escaping () -> Void
  ) {
    _viewModel = State(initialValue: viewModel)
    _camera = State(initialValue: QrCameraController(camera: camera))
    self.onHome = onHome
    self.onWelcome = onWelcome
  }

  public var body: some View {
    let phase = viewModel.state.phase
    BackupScaffold(
      title: L10n.string(.transferReceiveTitle),
      subtitle: phase == .scanning ? L10n.string(.transferReceiveScanHint) : nil,
      onBack: Self.leavesOnlyByItsEnd(phase) ? nil : { viewModel.onCancelClicked() }
    ) {
      // A warning, not a gate: the transfer goes on
      if viewModel.showNoScreenLockWarning {
        NoScreenLockCard()
      }
      content(phase)
    }
    .keepScreenOn(true)
    .onChange(of: scenePhase, initial: true) { updateCamera() }
    .task {
      for await event in viewModel.events.stream {
        switch event {
        case .goHome: onHome()
        case .goWelcome: onWelcome()
        }
      }
    }
  }

  /// Whether the screen is past the point of leaving: the archive is arriving, or the account is
  /// restored and only the notice about the old phone is left.
  static func leavesOnlyByItsEnd(_ phase: RestoreTransferPhase) -> Bool {
    switch phase {
    case .receiving, .oldPhoneNotTold: true
    case .scanning, .connecting, .showingDigits: false
    }
  }

  /// The words VoiceOver speaks for the digits: one by one, as Android's `joinToString(" ")`.
  static func spokenDigits(_ sas: String) -> String {
    sas.map(String.init).joined(separator: " ")
  }

  /// There is no lock to heed here: the session starts only when the restore ends, and until then
  /// the app counts as locked, which would keep the camera off.
  private func updateCamera() {
    camera.update(
      isSceneActive: scenePhase == .active, isAppLocked: false, isAnyModalVisible: false)
  }

  @ViewBuilder
  private func content(_ phase: RestoreTransferPhase) -> some View {
    switch phase {
    case .scanning:
      scanner(viewModel.state.error)
    case .connecting:
      ProgressPanel(message: L10n.string(.transferReceiveConnecting))
    case .showingDigits(let sas):
      VStack(spacing: NyxDimensions.spacingMedium) {
        Text(sas)
          .nyxTextStyleInLineBox(NyxTypography.displayLarge)
          .foregroundStyle(theme.colorScheme.onBackground)
          .multilineTextAlignment(.center)
        Text(L10n.string(.transferReceiveDigitsInstruction))
          .nyxTextStyleInLineBox(NyxTypography.titleMedium)
          .foregroundStyle(
            theme.colorScheme.onBackground.copy(alpha: SettingsDefaults.secondaryAlpha)
          )
          .multilineTextAlignment(.center)
      }
      .frame(maxWidth: .infinity)
      .padding(.vertical, NyxDimensions.spacingLarge)
      .accessibilityElement(children: .ignore)
      .accessibilityLabel(
        L10n.string(.transferReceiveDigitsContentDesc, Self.spokenDigits(sas))
      )
      .liveRegion(
        L10n.string(.transferReceiveDigitsContentDesc, Self.spokenDigits(sas)), .polite)
    case .receiving(let bytes):
      ProgressPanel(message: L10n.string(.transferReceiveReceiving), bytes: bytes)
    case .oldPhoneNotTold:
      BodyText(L10n.string(.transferReceiveOldPhoneNotTold), style: NyxTypography.titleMedium)
      GlassButton(
        L10n.string(.buttonIUnderstand),
        size: .medium,
        fillsWidth: true,
        action: viewModel.onOldPhoneNoticeRead
      )
    }
  }

  private func scanner(_ error: RestoreNotice?) -> some View {
    VStack(spacing: NyxDimensions.spacingMedium) {
      if let error {
        ErrorLine(L10n.string(BackupFailureText.key(for: error)))
      }
      QrCodeSquare(camera: camera) { [viewModel] code in viewModel.onQrScanned(code) }

      #if DEBUG
        // The simulator has no camera: a code is pasted instead. Not in a release build.
        GlassTextField(
          placeholder: "Paste the code", text: $pastedCode, label: "Code",
          capitalization: .never, autocorrects: false,
          identifier: NyxTestTags.transferPasteCode)
        FlatButton(String("Use code"), size: .medium, fillsWidth: true) {
          viewModel.onQrScanned(pastedCode)
          pastedCode = ""
        }
        .accessibilityIdentifier(NyxTestTags.transferUseCode)
      #endif
    }
  }
}
