import NyxDesignSystem
import NyxDomain
import NyxFoundation
import NyxL10n
import SwiftUI

/// Settings, Delete account.
public struct DeleteAccountScreen: View {
  @State private var viewModel: DeleteAccountViewModel
  private let onBack: () -> Void

  @Environment(\.nyxTheme) private var theme
  @Environment(\.openURL) private var openURL
  @Environment(\.inAppNotifier) private var notifier

  public init(viewModel: DeleteAccountViewModel, onBack: @escaping () -> Void) {
    _viewModel = State(initialValue: viewModel)
    self.onBack = onBack
  }

  public var body: some View {
    let state = viewModel.state
    ZStack {
      BackupScaffold(
        title: L10n.string(.settingsDeleteAccount), onBack: state.working ? nil : onBack
      ) {
        if state.working {
          progress
        } else {
          content(state)
        }
      }
      .floatingBottomAction(isVisible: !state.working) { actions(state) }
      .modalBlur(state.confirming)

      DeleteConfirmationModal(
        isVisible: state.confirming,
        itemType: .chat,
        title: L10n.string(.deleteAccountConfirmTitle),
        message: L10n.string(.deleteAccountConfirmMessage),
        confirmLabel: L10n.string(.deleteAccountAction),
        onDeleteConfirmed: { _ in viewModel.onConfirmed() },
        onDismiss: viewModel.onConfirmDismissed)
    }
    .pinStepUp(viewModel.stepUp, subtitle: L10n.string(.deleteAccountStepUpSubtitle))
    .toolbar(.hidden, for: .navigationBar)
    .accessibilityAction(.escape) { if !state.working { onBack() } }
    .task { viewModel.onAppear() }
  }

  @ViewBuilder
  private func content(_ state: DeleteAccountUiState) -> some View {
    Text(L10n.string(.deleteAccountBody))
      .settingsTextStyle(NyxTypography.bodyMedium)
      .foregroundStyle(supporting)

    VStack(alignment: .leading, spacing: NyxDimensions.spacingSmall) {
      ForEach(Self.limitKeys(handsOver: viewModel.handsOver), id: \.self) { key in
        Text(L10n.string(key))
          .settingsTextStyle(NyxTypography.bodySmall)
          .foregroundStyle(supporting)
      }
    }
    .frame(maxWidth: .infinity, alignment: .leading)

    adminGroups

    Button(action: openHowItWorks) {
      Text(L10n.string(.deleteAccountHowItWorks))
        .underline()
        .settingsTextStyle(NyxTypography.bodyMedium)
        .foregroundStyle(theme.colorScheme.onBackground.color)
        .frame(maxWidth: .infinity, minHeight: NyxDimensions.minTouchTarget, alignment: .leading)
        .contentShape(Rectangle())
    }
    .buttonStyle(.plain)

    if state.wipeFailed {
      ErrorBanner(message: L10n.string(.deleteAccountWipeFailed))
    } else if state.failed {
      ErrorBanner(
        message: L10n.string(
          state.groupsLeft ? .deleteAccountFailedGroupsLeft : .deleteAccountFailed))
    }
  }

  /// The groups the account is admin of, each with who gets it.
  @ViewBuilder
  private var adminGroups: some View {
    if !viewModel.groups.isEmpty {
      VStack(alignment: .leading, spacing: NyxDimensions.spacingSmall) {
        Text(L10n.string(.deleteAccountGroups))
          .settingsTextStyle(NyxTypography.bodyMedium)
          .foregroundStyle(theme.colorScheme.onBackground.color)
        ForEach(viewModel.groups, id: \.groupId) { group in
          VStack(alignment: .leading, spacing: 0) {
            Text(group.name)
              .settingsTextStyle(NyxTypography.bodyMedium)
              .foregroundStyle(theme.colorScheme.onBackground.color)
            Text(Self.nextAdminLine(group))
              .settingsTextStyle(NyxTypography.bodySmall)
              .foregroundStyle(supporting)
          }
        }
      }
      .frame(maxWidth: .infinity, alignment: .leading)
    }
  }

  static func nextAdminLine(_ group: AdminGroup) -> String {
    group.successorName.map { L10n.string(.deleteAccountGroupNext, $0) }
      ?? L10n.string(.deleteAccountGroupNone)
  }

  private func actions(_ state: DeleteAccountUiState) -> some View {
    VStack(spacing: NyxDimensions.buttonGap) {
      if state.wipeFailed {
        eraseOnlyButton
      } else if state.failed {
        GlassButton(
          L10n.string(.deleteAccountRetry), size: .medium, fillsWidth: true, icon: nil,
          action: viewModel.onRetry)
        eraseOnlyButton
      } else {
        GlassButton(
          L10n.string(.deleteAccountAction), size: .medium, fillsWidth: true, icon: nil,
          action: viewModel.onDeleteClicked)
      }
    }
  }

  private var eraseOnlyButton: some View {
    FlatButton(
      L10n.string(.deleteAccountEraseOnly), size: .medium, fillsWidth: true,
      action: viewModel.onEraseOnly)
  }

  private var progress: some View {
    VStack(spacing: NyxDimensions.spacingMedium) {
      ProgressView()
        .progressViewStyle(.circular)
        .controlSize(.large)
        .tint(supporting)
        .accessibilityLabel(L10n.string(.deleteAccountProgress))
      Text(L10n.string(.deleteAccountProgress))
        .settingsTextStyle(NyxTypography.bodyMedium)
        .foregroundStyle(supporting)
    }
    .frame(maxWidth: .infinity)
    .padding(.vertical, NyxDimensions.spacingXLarge)
  }

  private var supporting: Color {
    theme.colorScheme.onBackground.copy(alpha: SettingsDefaults.supportingAlpha).color
  }

  /// The site's page in the language of the app's text.
  static func howItWorksURL(localizer: Localizer = .shared) -> URL? {
    URL(
      string: "\(AppConstants.Site.baseURL)/\(localizer.string(.siteLanguage))/delete-account/")
  }

  private func openHowItWorks() {
    guard let url = Self.howItWorksURL() else { return }
    openURL(url) { accepted in
      if !accepted { notifier?.show(.error, .chatLinkNoApp) }
    }
  }

  /// The lines under the explanation: what the delete leaves.
  static func limitKeys(handsOver: Bool) -> [L10nKey] {
    [
      handsOver ? .deleteAccountLimitContactsHandover : .deleteAccountLimitContacts,
      .deleteAccountLimitSubscription, .deleteAccountLimitBackups, .deleteAccountLimitMailboxes,
    ]
  }
}
