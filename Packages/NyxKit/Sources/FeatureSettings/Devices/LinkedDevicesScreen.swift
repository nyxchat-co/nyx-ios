import FeatureContacts
import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI

/// Settings, Linked devices. Only the main device links, lists and removes; a linked device is
/// told so. The scanner takes the link code of a new device and nothing else.
public struct LinkedDevicesScreen: View {
  @State private var viewModel: LinkedDevicesViewModel
  @State private var camera: QrCameraController
  private let isAppLocked: Bool
  private let onBack: () -> Void

  @Environment(\.nyxTheme) private var theme
  @Environment(\.scenePhase) private var scenePhase
  #if DEBUG
    @State private var pastedCode = ""
  #endif

  public init(
    viewModel: LinkedDevicesViewModel, camera: any QrCodeCamera, isAppLocked: Bool,
    onBack: @escaping () -> Void
  ) {
    _viewModel = State(initialValue: viewModel)
    _camera = State(initialValue: QrCameraController(camera: camera))
    self.isAppLocked = isAppLocked
    self.onBack = onBack
  }

  public var body: some View {
    let state = viewModel.state
    ZStack {
      BackupScaffold(
        title: L10n.string(.linkedDevicesTitle),
        subtitle: L10n.string(state.isMain ? .linkedDevicesSubtitle : .linkedDevicesIsLinked),
        onBack: onBack
      ) {
        if state.isMain {
          if state.scanning { scanner } else { list(state) }
        } else if state.belowMaximum.thisDevice {
          Text(L10n.string(.maxAnonymityRelinkThis))
            .settingsTextStyle(NyxTypography.bodyMedium)
            .foregroundStyle(supporting)
            .frame(maxWidth: .infinity, alignment: .leading)
        }
      }
      .floatingBottomAction(isVisible: state.isMain && !state.scanning) {
        let inProgress = state.busy || state.linking
        VStack(spacing: NyxDimensions.buttonGap) {
          GlassButton(
            L10n.string(.linkedDevicesLink), size: .large, fillsWidth: true,
            enabled: !inProgress, action: viewModel.onLinkClicked)
          if inProgress {
            FlatButton(
              L10n.string(.backupActionCancel), size: .medium, fillsWidth: true,
              action: viewModel.onLinkCancelled)
          }
        }
      }
      .modalBlur(state.removing != nil)

      InfoModal(
        isVisible: state.removing != nil,
        title: L10n.string(.linkedDevicesRemoveTitle),
        message: L10n.string(
          .linkedDevicesRemoveMessage,
          Self.name(state.removing)),
        primaryButtonText: L10n.string(.linkedDevicesRemove),
        secondaryButtonText: L10n.string(.backupActionCancel),
        onPrimaryClick: viewModel.onRemoveConfirmed,
        onSecondaryClick: viewModel.onRemoveDismissed,
        onDismiss: viewModel.onRemoveDismissed)
    }
    .pinStepUp(viewModel.stepUp)
    .toolbar(.hidden, for: .navigationBar)
    .accessibilityAction(.escape, onBack)
    .task { await viewModel.watch() }
    .onChange(of: scenePhase, initial: true) { updateCamera() }
    .onChange(of: isAppLocked, initial: true) { updateCamera() }
    .onChange(of: state.scanning) { updateCamera() }
  }

  static func name(_ row: LinkedDeviceRow?) -> String {
    guard let row, !row.name.isEmpty else { return L10n.string(.linkedDevicesPendingName) }
    return row.name
  }

  /// What the list says under a device for the platform code of its link: the product's name, the
  /// same in every language, and "Computer" for a desktop, whose code names no system. A code not
  /// known here is shown as it is.
  static func platformName(_ code: String) -> String {
    switch code {
    case "ios": "iOS"
    case "android": "Android"
    case "macos": "macOS"
    case "windows": "Windows"
    case "linux": "Linux"
    case "desktop": L10n.string(.linkedDevicesPlatformComputer)
    default: code
    }
  }

  /// What the list says under a device: that it has not answered, that it was linked below
  /// maximum, or its platform.
  static func supportingText(_ row: LinkedDeviceRow, belowMaximum: RelinkNeed) -> String {
    if row.pending { return L10n.string(.linkedDevicesPending) }
    if belowMaximum.devices.contains(where: { $0.id == row.id }) {
      return L10n.string(.maxAnonymityRelinkRow)
    }
    return platformName(row.platform)
  }

  private var supporting: Color {
    theme.colorScheme.onBackground.copy(alpha: SettingsDefaults.secondaryAlpha).color
  }

  private func updateCamera() {
    camera.update(
      isSceneActive: scenePhase == .active && viewModel.state.scanning,
      isAppLocked: isAppLocked, isAnyModalVisible: false)
  }

  @ViewBuilder
  private func list(_ state: LinkedDevicesUiState) -> some View {
    if let refusal = state.refusal { errorLine(L10n.string(refusal.key)) }
    if let notice = state.notice, notice != .linked { errorLine(L10n.string(notice.key)) }
    if state.busy || state.linking {
      linkingProgress
    }
    if state.devices.isEmpty {
      Text(L10n.string(.linkedDevicesNone))
        .settingsTextStyle(NyxTypography.bodyMedium)
        .foregroundStyle(supporting)
    } else {
      SettingsCard {
        ForEach(Array(state.devices.enumerated()), id: \.element.id) { index, row in
          if index > 0 { SettingsSectionDivider() }
          SettingsRow(
            label: Self.name(row),
            onClick: { viewModel.onRemoveClicked(row) },
            onClickLabel: L10n.string(.linkedDevicesRemove),
            supportingText: Self.supportingText(row, belowMaximum: state.belowMaximum))
        }
      }
    }
  }

  private var scanner: some View {
    VStack(spacing: NyxDimensions.spacingMedium) {
      Text(L10n.string(.linkedDevicesScanHint))
        .settingsTextStyle(NyxTypography.bodyMedium)
        .foregroundStyle(supporting)
        .frame(maxWidth: .infinity, alignment: .leading)
      QrCodeSquare(camera: camera) { [viewModel] code in viewModel.onCodeScanned(code) }

      #if DEBUG
        // The simulator has no camera: a code is pasted instead. Not in a release build.
        GlassTextField(
          placeholder: "Paste the code", text: $pastedCode, label: "Code",
          capitalization: .never, autocorrects: false)
        FlatButton(String("Use code"), size: .medium, fillsWidth: true) {
          viewModel.onCodeScanned(pastedCode)
          pastedCode = ""
        }
      #endif

      FlatButton(
        L10n.string(.backupActionCancel), size: .medium, fillsWidth: true,
        action: viewModel.onScanCancelled)
    }
  }

  private var linkingProgress: some View {
    VStack(spacing: NyxDimensions.spacingMedium) {
      ProgressView()
        .tint(supporting)
        .accessibilityHidden(true)
      Text(L10n.string(LinkedDevicesNotice.linked.key))
        .nyxTextStyleInLineBox(NyxTypography.titleMedium)
        .foregroundStyle(theme.colorScheme.onBackground)
        .multilineTextAlignment(.center)
        .liveRegion(L10n.string(LinkedDevicesNotice.linked.key), .polite)
    }
    .frame(maxWidth: .infinity)
    .padding(.vertical, NyxDimensions.spacingLarge)
  }

  private func errorLine(_ text: String) -> some View {
    Text(text)
      .nyxTextStyleInLineBox(NyxTypography.bodyMedium)
      .foregroundStyle(theme.colorScheme.error)
      .frame(maxWidth: .infinity, alignment: .leading)
      .liveRegion(text, .assertive)
  }
}
