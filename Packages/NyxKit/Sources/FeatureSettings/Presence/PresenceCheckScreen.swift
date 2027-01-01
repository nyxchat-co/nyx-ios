import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI

/// Settings, Security, Presence check.
///
/// The screen reads the check each time it comes on screen and when the app comes back to the front,
/// so the deadline it shows is the one after the last unlock.
public struct PresenceCheckScreen: View {
  @State private var viewModel: PresenceCheckViewModel
  private let onBack: () -> Void

  @Environment(\.nyxTheme) private var theme
  @Environment(\.scenePhase) private var scenePhase
  @Environment(\.inAppNotifier) private var notifier

  public init(viewModel: PresenceCheckViewModel, onBack: @escaping () -> Void) {
    _viewModel = State(initialValue: viewModel)
    self.onBack = onBack
  }

  public var body: some View {
    let state = viewModel.state
    ZStack {
      BackupScaffold(title: L10n.string(.settingsSecurityPresence), onBack: onBack) {
        Text(L10n.string(.presenceExplainer))
          .settingsTextStyle(NyxTypography.bodyMedium)
          .foregroundStyle(supporting)

        SettingsSection(title: L10n.string(.presenceToggle)) {
          SettingsToggleRow(
            label: L10n.string(.presenceToggle),
            checked: state.enabled,
            onCheckedChange: viewModel.onToggle,
            onToggleLabel: L10n.string(.presenceToggle),
            toggleStateDescription: L10n.string(state.enabled ? .backupStateOn : .backupStateOff),
            supportingText: state.deadlineWallMs.map {
              L10n.string(.settingsSecurityPresenceOn, state.interval.label) + "\n"
                + L10n.string(.presenceDeadline, PresenceCopy.deadline($0))
            })
        }

        Text(L10n.string(.presenceUnlockHint))
          .settingsTextStyle(NyxTypography.bodySmall)
          .foregroundStyle(supporting)

        if state.enabled && state.notificationsOff {
          warning(L10n.string(.presenceWarningNotifications))
        }

        VStack(alignment: .leading, spacing: NyxDimensions.settingsSectionHeaderSpacing) {
          Text(L10n.string(.presenceLimitsTitle))
            .settingsTextStyle(NyxTypography.titleLarge)
            .foregroundStyle(theme.colorScheme.onBackground)
            .accessibilityAddTraits(.isHeader)
          VStack(alignment: .leading, spacing: NyxDimensions.spacingSmall) {
            ForEach(PresenceCopy.limitKeys, id: \.self) { key in
              Text(L10n.string(key))
                .settingsTextStyle(NyxTypography.bodySmall)
                .foregroundStyle(supporting)
            }
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
      }
      .modalBlur(state.showEnableDialog)

      if state.showEnableDialog {
        BottomSheetModal(
          title: L10n.string(.presenceEnableTitle), onDismiss: viewModel.onEnableDismissed
        ) {
          VStack(alignment: .leading, spacing: NyxDimensions.sectionGap) {
            Text(L10n.string(.presenceEnableBody, state.interval.label))
              .settingsTextStyle(NyxTypography.bodyMedium)
              .foregroundStyle(supporting)
            VStack(spacing: NyxDimensions.spacingXSmall) {
              ForEach(PresenceInterval.allCases, id: \.self) { interval in
                LockTimeoutItem(label: interval.label, isSelected: interval == state.interval) {
                  viewModel.onIntervalPicked(interval)
                }
              }
            }
            .accessibilityElement(children: .contain)
            ModalButtons(
              primary: L10n.string(.presenceEnableConfirm), onPrimary: viewModel.onEnableConfirmed,
              cancel: L10n.string(.buttonCancel), onCancel: viewModel.onEnableDismissed)
          }
          .padding(.horizontal, NyxDimensions.spacingSmall)
        }
      }
    }
    .pinStepUp(viewModel.stepUp, subtitle: L10n.string(.presenceStepUpSubtitle))
    .toolbar(.hidden, for: .navigationBar)
    .accessibilityAction(.escape, onBack)
    .onAppear { viewModel.refresh() }
    .onChange(of: scenePhase) { _, phase in
      if phase == .active { viewModel.refresh() }
    }
    .onChange(of: state.saveFailures) { notifier?.show(.error, .presenceSaveFailed) }
  }

  private var supporting: Color {
    theme.colorScheme.onBackground.copy(alpha: SettingsDefaults.supportingAlpha).color
  }

  private func warning(_ text: String) -> some View {
    Text(text)
      .settingsTextStyle(NyxTypography.bodyMedium)
      .foregroundStyle(theme.colorScheme.error)
      .frame(maxWidth: .infinity, alignment: .leading)
  }
}

/// The texts of the presence check screens, which the screens and the tests share.
enum PresenceCopy {
  /// The lines of "What it can't do". iOS decides when the app runs in the background, so its
  /// first line is the app's own, not Android's, which names Force stop and battery savers.
  static let limitKeys: [L10nKey] = [
    .presenceLimitRunning, .presenceLimitClock, .presenceLimitPin, .presenceLimitBackups,
  ]

  /// The deadline as `locale` writes a date and a time.
  static func deadline(_ wallMs: Int64, locale: Locale = L10n.locale) -> String {
    Date(timeIntervalSince1970: Double(wallMs) / 1_000)
      .formatted(
        Date.FormatStyle(
          date: .abbreviated, time: .shortened, locale: locale, calendar: locale.calendar))
  }
}

extension PresenceInterval {
  /// The key of the rung's name, in the picker and in the sentences that use it.
  var labelKey: L10nKey {
    switch self {
    case .hours24: .presenceInterval24h
    case .days3: .presenceInterval3d
    case .days7: .presenceInterval7d
    case .days14: .presenceInterval14d
    case .days30: .presenceInterval30d
    }
  }

  /// The rung's name in the app's language.
  var label: String { L10n.string(labelKey) }
}
