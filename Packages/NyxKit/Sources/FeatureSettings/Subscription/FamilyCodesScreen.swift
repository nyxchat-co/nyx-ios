import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI

/// Subscription, Family codes: the payer of a family plan makes up to four codes and hands each to
/// a person, who redeems it. A tap on a code copies it.
public struct FamilyCodesScreen: View {
  @State private var viewModel: FamilyCodesViewModel
  private let onBack: () -> Void

  @Environment(\.nyxTheme) private var theme

  public init(viewModel: FamilyCodesViewModel, onBack: @escaping () -> Void) {
    _viewModel = State(initialValue: viewModel)
    self.onBack = onBack
  }

  public var body: some View {
    let state = viewModel.state
    ZStack {
      BackupScaffold(title: L10n.string(.familyTitle), onBack: onBack) {
        Text(L10n.string(.familyIntro, FamilyPlan.maxCodes))
          .settingsTextStyle(NyxTypography.bodyMedium)
          .foregroundStyle(theme.colorScheme.onBackground.color)
        if let error = state.error {
          Text(L10n.string(error.key))
            .settingsTextStyle(NyxTypography.bodyMedium)
            .foregroundStyle(theme.colorScheme.error)
        }
        if !state.codes.isEmpty { codes(state.codes) }
        if state.codes.count < FamilyPlan.maxCodes {
          GlassButton(
            L10n.string(.familyAdd), size: .large, fillsWidth: true, enabled: !state.isBusy,
            icon: nil, action: viewModel.onAddClicked)
        }
        if state.isRejected {
          ModalCancelButton(
            L10n.string(.familyReset), enabled: !state.isBusy, action: viewModel.onResetClicked)
        }
      }
      .modalBlur(state.removing != nil || state.confirmingReset || state.confirmingAdd)

      if state.confirmingAdd {
        BottomSheetModal(
          title: L10n.string(.familyAddTitle), onDismiss: viewModel.onAddDismissed
        ) {
          VStack(alignment: .leading, spacing: NyxDimensions.sectionGap) {
            Text(L10n.string(.familyAddBody))
              .settingsTextStyle(NyxTypography.bodyMedium)
              .foregroundStyle(theme.colorScheme.onBackground.color)
            ModalButtons(
              primary: L10n.string(.familyAddConfirm), onPrimary: viewModel.onAddConfirmed,
              cancel: L10n.string(.familyCancel), onCancel: viewModel.onAddDismissed)
          }
          .padding(.horizontal, NyxDimensions.spacingSmall)
        }
      } else if state.confirmingReset {
        BottomSheetModal(
          title: L10n.string(.familyReset), onDismiss: viewModel.onResetDismissed
        ) {
          VStack(alignment: .leading, spacing: NyxDimensions.sectionGap) {
            Text(L10n.string(.familyResetConfirm))
              .settingsTextStyle(NyxTypography.bodyMedium)
              .foregroundStyle(theme.colorScheme.onBackground.color)
            ModalButtons(
              primary: L10n.string(.familyReset), onPrimary: viewModel.onResetConfirmed,
              cancel: L10n.string(.familyCancel), onCancel: viewModel.onResetDismissed)
          }
          .padding(.horizontal, NyxDimensions.spacingSmall)
        }
      } else if state.removing != nil {
        BottomSheetModal(
          title: L10n.string(.familyRemoveTitle), onDismiss: viewModel.onRemoveDismissed
        ) {
          VStack(alignment: .leading, spacing: NyxDimensions.sectionGap) {
            Text(
              L10n.string(
                state.removingCancelsOthers ? .familyRemoveBodyOthers : .familyRemoveBody)
            )
            .settingsTextStyle(NyxTypography.bodyMedium)
            .foregroundStyle(theme.colorScheme.onBackground.color)
            ModalButtons(
              primary: L10n.string(.familyRemove), onPrimary: viewModel.onRemoveConfirmed,
              cancel: L10n.string(.familyCancel), onCancel: viewModel.onRemoveDismissed)
          }
          .padding(.horizontal, NyxDimensions.spacingSmall)
        }
      }
    }
    .toolbar(.hidden, for: .navigationBar)
    .accessibilityAction(.escape, onBack)
    .onAppear { viewModel.onAppear() }
  }

  private func codes(_ codes: [String]) -> some View {
    SettingsSection(title: L10n.string(.familyCodesSection)) {
      ForEach(Array(codes.enumerated()), id: \.element) { index, code in
        if index > 0 { SettingsSectionDivider() }
        SettingsRow(
          label: code, onClick: { SensitivePasteboard.copy(code) },
          onClickLabel: L10n.string(.familyCopy), showChevron: false
        ) {
          FlatButton(
            L10n.string(.familyRemove), size: .small, enabled: !viewModel.state.isBusy,
            action: { viewModel.onRemoveClicked(code) })
        }
      }
    }
  }
}
