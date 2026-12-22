import NyxDesignSystem
import NyxL10n
import SwiftUI

/// Onboarding step 2: offer to unlock with a biometric.
///
/// "Allow" shows the system's biometric prompt and, once it accepts a biometric, turns biometric
/// unlock on; with nothing enrolled the button reads "Go to Settings" and explains first, in a
/// modal over the blurred screen, that biometrics are set up in the device's settings. "Maybe
/// later" goes on without. A device without a sensor skips the screen, and the state is read
/// again each time the app comes back to the front, as from the settings. Once the choice is
/// stored the screen calls `onSetupComplete`, Android's move to `ABOUT_YOU`; there is no way
/// back, as Android's `BackHandler` swallows the back press.
public struct BiometricsScreen: View {
  @State private var viewModel: BiometricsViewModel
  @State private var screen: BiometricsScreenModel
  private let onSetupComplete: () -> Void

  @Environment(\.scenePhase) private var scenePhase

  /// `device` defaults to the device's LocalAuthentication; the previews and the tests pass one of
  /// their own. The screen reads it once it appears, not here.
  public init(
    viewModel: BiometricsViewModel,
    device: any BiometricsDevice = LocalAuthenticationBiometricsDevice(),
    onSetupComplete: @escaping () -> Void
  ) {
    _viewModel = State(initialValue: viewModel)
    _screen = State(initialValue: BiometricsScreenModel(device: device))
    self.onSetupComplete = onSetupComplete
  }

  public var body: some View {
    BiometricsContent(
      isEnrolled: screen.isEnrolled,
      errorMessage: screen.errorMessage,
      showSettingsModal: screen.showSettingsModal,
      onAllowClicked: {
        Task {
          await screen.handleBiometricsDialog(onAuthenticated: viewModel.enableBiometrics)
        }
      },
      onMaybeLaterClicked: viewModel.skipBiometrics,
      onSettingsModalConfirmed: { Task { await screen.onSettingsModalConfirmed() } },
      onSettingsModalDismissed: screen.onSettingsModalDismissed
    )
    .onboardingStepChrome()
    .onAppear { screen.onAppear() }
    .onChange(of: viewModel.state.setupComplete, initial: true) { _, setupComplete in
      if setupComplete { onSetupComplete() }
    }
    .onChange(of: screen.hasNoHardware, initial: true) { _, hasNoHardware in
      // Nothing to offer on a device without a sensor: skip the screen.
      if hasNoHardware { viewModel.skipBiometrics() }
    }
    .onChange(of: scenePhase) { _, phase in
      if phase == .active { screen.refreshStatus() }
    }
  }
}

/// `BiometricsScreen` drawn from its state, so a preview can show any.
struct BiometricsContent: View {
  @Environment(\.nyxTheme) private var theme
  /// The padding at the sides and the space between the sections, 40 points.
  static let padding: CGFloat = .ui(40)
  /// The side of the sensor icons, 40 points.
  static let iconSize: CGFloat = .ui(40)
  /// The corners of the sensor card, 20 points.
  static let cardCornerRadius: CGFloat = .ui(20)

  static let titleStyle = NyxTypography.ambient.merging(
    fontFamily: .bricolageGrotesque, fontWeight: .normal, fontSize: .ui(36), lineHeight: .ui(40),
    letterSpacing: .ui(-1.8))
  static let subtitleStyle = NyxTypography.ambient.merging(
    fontFamily: .inter, fontWeight: .normal, fontSize: .ui(16))
  static let sensorStyle = NyxTypography.ambient.merging(
    fontFamily: .bricolageGrotesque, fontWeight: .normal, fontSize: .ui(20),
    letterSpacing: .ui(-1.0))

  let isEnrolled: Bool
  let errorMessage: String?
  let showSettingsModal: Bool
  let onAllowClicked: () -> Void
  let onMaybeLaterClicked: () -> Void
  let onSettingsModalConfirmed: () -> Void
  let onSettingsModalDismissed: () -> Void

  var body: some View {
    ZStack {
      ScrollingScreenColumn {
        VStack(alignment: .leading, spacing: Self.padding) {
          Spacer()
            .frame(height: .ui(20))

          VStack(alignment: .leading, spacing: NyxDimensions.textGapTight) {
            Text(L10n.string(.biometricsTitleMain))
              .nyxTextStyle(Self.titleStyle)
              .foregroundStyle(theme.colors.content)
              .frame(maxWidth: .infinity, alignment: .leading)
            Text(L10n.string(.biometricsSubtitleMain))
              .nyxTextStyle(Self.subtitleStyle)
              .foregroundStyle(theme.colors.contentSecondary)
              .frame(maxWidth: .infinity, alignment: .leading)
          }

          sensorCard

          Spacer(minLength: 0)

          // Android's column puts its 40 point spacing around the error too; it sits in the same
          // place here.
          if let errorMessage {
            Text(errorMessage)
              .nyxTextStyle(Self.subtitleStyle)
              .foregroundStyle(theme.colors.errorText)
              .frame(maxWidth: .infinity, alignment: .leading)
              .padding(.bottom, .ui(16))
          }

        }
        .padding(.horizontal, Self.padding)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
      }
      .background(theme.colors.background.color.ignoresSafeArea())
      .bottomActionBar {
        GlassButton(
          L10n.string(isEnrolled ? .biometricsButtonAllow : .biometricsButtonGoToSettings),
          size: .large,
          fillsWidth: true,
          icon: nil,
          action: onAllowClicked
        )
        FlatButton(
          L10n.string(.biometricsMaybeLater), size: .large, fillsWidth: true,
          action: onMaybeLaterClicked)
      }
      .modalBlur(showSettingsModal)

      InfoModal(
        isVisible: showSettingsModal,
        title: L10n.string(.biometricSettingsModalTitle),
        message: L10n.string(.biometricSettingsModalMessage),
        primaryButtonText: L10n.string(.biometricSettingsModalOk),
        secondaryButtonText: L10n.string(.biometricSettingsModalCancel),
        onPrimaryClick: onSettingsModalConfirmed,
        onSecondaryClick: onSettingsModalDismissed,
        onDismiss: onSettingsModalDismissed
      )
    }
  }

  /// Both sensors side by side over "Biometric", in a rounded outline. The type cannot be told
  /// reliably, so it shows both, as Android does.
  private var sensorCard: some View {
    VStack(spacing: .ui(12)) {
      HStack(spacing: .ui(16)) {
        NyxIconView(
          icon: .fingerprint, size: Self.iconSize,
          label: L10n.string(.biometricTypeFingerprint))
        NyxIconView(
          icon: .faceId, size: Self.iconSize,
          label: L10n.string(.biometricTypeFaceRecognition))
      }
      .foregroundStyle(theme.colors.content)

      Text(L10n.string(.biometricTypeBiometric))
        .nyxTextStyle(Self.sensorStyle)
        .foregroundStyle(theme.colors.content)
    }
    .frame(maxWidth: .infinity)
    .padding(.horizontal, .ui(40))
    .padding(.vertical, .ui(20))
    .overlay(
      RoundedRectangle(cornerRadius: Self.cardCornerRadius)
        .strokeBorder(theme.colors.content.copy(alpha: 0.25), lineWidth: 1)
    )
  }
}

#Preview("BiometricsScreen") {
  BiometricsContent(
    isEnrolled: true,
    errorMessage: nil,
    showSettingsModal: false,
    onAllowClicked: {},
    onMaybeLaterClicked: {},
    onSettingsModalConfirmed: {},
    onSettingsModalDismissed: {}
  )
  .nyxTheme()
}

#Preview("BiometricsScreen, not enrolled") {
  BiometricsContent(
    isEnrolled: false,
    errorMessage: L10n.string(.biometricErrorAuthenticationFailed),
    showSettingsModal: false,
    onAllowClicked: {},
    onMaybeLaterClicked: {},
    onSettingsModalConfirmed: {},
    onSettingsModalDismissed: {}
  )
  .nyxTheme()
}

#Preview("BiometricsScreen, settings modal") {
  BiometricsContent(
    isEnrolled: false,
    errorMessage: nil,
    showSettingsModal: true,
    onAllowClicked: {},
    onMaybeLaterClicked: {},
    onSettingsModalConfirmed: {},
    onSettingsModalDismissed: {}
  )
  .nyxTheme()
}
