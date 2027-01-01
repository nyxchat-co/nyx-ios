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
      .modalBlur(state.removing != nil || state.declaring)

      removeModal(state)
      declareModal(state)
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
  /// maximum, that it cannot be cut off yet, or its platform.
  static func supportingText(_ row: LinkedDeviceRow, belowMaximum: RelinkNeed) -> String {
    if row.pending { return L10n.string(.linkedDevicesPending) }
    if belowMaximum.devices.contains(where: { $0.id == row.id }) {
      return L10n.string(.maxAnonymityRelinkRow)
    }
    if row.cannotBeCut { return L10n.string(.linkedDevicesCannotCut) }
    return platformName(row.platform)
  }

  /// What the removal dialog says: what is removed, at Maximum and for a device with no closing
  /// when to say it is lost, and what saying so costs.
  static func removalMessage(_ row: LinkedDeviceRow?, maximum: Bool) -> String {
    let removal = L10n.string(.linkedDevicesRemoveMessage, name(row))
    // A device that never answered holds nothing, and no contact has heard of it
    guard let row, !row.pending else { return removal }
    let when = maximum || row.cannotBeCut ? L10n.string(.linkedDevicesLostWhen) : nil
    return [removal, when, lostCost(maximum: maximum)].compactMap { $0 }.joined(separator: "\n\n")
  }

  static func lostCost(maximum: Bool) -> String {
    L10n.string(maximum ? .linkedDevicesLostCostMaximum : .linkedDevicesLostCost)
  }

  /// The line on what is left of a removal.
  static func removedText(_ removal: RemovalStatus) -> String {
    removal.untold > 0
      ? L10n.plural(.linkedDevicesUntold, count: removal.untold)
      : L10n.string(.linkedDevicesNotCut)
  }

  /// Removing a device, with the second choice for one that was lost or stolen.
  private func removeModal(_ state: LinkedDevicesUiState) -> some View {
    let pending = state.removing?.pending ?? false
    let cancel = L10n.string(.backupActionCancel)
    return InfoModal(
      isVisible: state.removing != nil,
      title: L10n.string(.linkedDevicesRemoveTitle),
      message: Self.removalMessage(state.removing, maximum: state.maximum),
      primaryButtonText: L10n.string(.linkedDevicesRemove),
      secondaryButtonText: pending ? cancel : L10n.string(.linkedDevicesLost),
      tertiaryButtonText: pending ? nil : cancel,
      onPrimaryClick: viewModel.onRemoveConfirmed,
      onSecondaryClick: pending ? viewModel.onRemoveDismissed : viewModel.onLostOrStolen,
      onTertiaryClick: viewModel.onRemoveDismissed,
      onDismiss: viewModel.onRemoveDismissed)
  }

  /// Saying so of a device that is already removed.
  private func declareModal(_ state: LinkedDevicesUiState) -> some View {
    InfoModal(
      isVisible: state.declaring,
      title: L10n.string(.linkedDevicesRemovedTitle),
      message: Self.lostCost(maximum: state.maximum),
      primaryButtonText: L10n.string(.linkedDevicesLost),
      secondaryButtonText: L10n.string(.backupActionCancel),
      onPrimaryClick: viewModel.onRemovedLost,
      onSecondaryClick: viewModel.onRemovedDismissed,
      onDismiss: viewModel.onRemovedDismissed)
  }

  /// A button to say the removed device was lost or stolen, while that would still send
  /// something; plain text otherwise.
  @ViewBuilder
  private func removedLine(_ removal: RemovalStatus) -> some View {
    let line = Self.removedText(removal)
    if removal.mayDeclare {
      let lost = L10n.string(.linkedDevicesLost)
      SettingsCard {
        SettingsRow(
          label: line, onClick: viewModel.onRemovedClicked, onClickLabel: lost,
          supportingText: lost)
      }
    } else {
      Text(line)
        .settingsTextStyle(NyxTypography.bodyMedium)
        .foregroundStyle(supporting)
        .frame(maxWidth: .infinity, alignment: .leading)
    }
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
    if state.removal.untold > 0 || state.removal.held { removedLine(state.removal) }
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
