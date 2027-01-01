import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI

/// The paywall. It is the last step of setup, and opens from the plan in Settings, on arrival at
/// Home when setup left it undone, and from the places that need a subscription. The arrow leaves
/// it; the setup step has none, only Continue free.
public struct SubscriptionScreen: View {
  @State private var viewModel: SubscriptionViewModel
  @State private var isRedeeming = false
  private let redeemCode: RedeemCodeViewModel
  private let onBack: () -> Void

  @Environment(\.nyxTheme) private var theme
  @Environment(\.locale) private var locale

  public init(
    viewModel: SubscriptionViewModel, redeemCode: RedeemCodeViewModel,
    onBack: @escaping () -> Void
  ) {
    _viewModel = State(initialValue: viewModel)
    self.redeemCode = redeemCode
    self.onBack = onBack
  }

  public var body: some View {
    let state = viewModel.state
    let arrow: (() -> Void)? = viewModel.reason == .setup ? nil : { leave() }
    let isLinked = state.status?.isLinked == true
    // Said in place of the reason: that names a subscription, which this person has
    let usedUp =
      viewModel.reason == .change
      ? nil : state.status.flatMap { SubscriptionCopy.monthUsedUp($0, locale: locale) }
    ZStack {
      BackupScaffold(title: L10n.string(.paywallTitle), onBack: arrow) {
        if viewModel.showsStoreUnavailableCard { storeUnavailableCard }
        Text(usedUp ?? SubscriptionCopy.reason(isLinked ? .linked : viewModel.reason))
          .settingsTextStyle(NyxTypography.bodyLarge)
          .foregroundStyle(theme.colorScheme.onBackground)
        if viewModel.reason == .contact, !isLinked, usedUp == nil {
          note(L10n.string(.paywallReasonContactNote), NyxTypography.bodyMedium, alpha: 1)
        }
        if let notice = state.notice, !viewModel.showsStoreUnavailableCard {
          note(SubscriptionCopy.notice(notice), NyxTypography.bodyMedium, alpha: 0.75)
        }
        if !state.isLoaded || state.waitsForKeys {
          note(L10n.string(.paywallPreparing), NyxTypography.bodyMedium)
        }
        if !isLinked {
          if SubscriptionCompare.isShown(reason: viewModel.reason, isLinked: isLinked) {
            SubscriptionCompare()
          }
          if !state.offers.isEmpty { offers(state) }
          if viewModel.reason != .change { alreadySubscribed(state) }
          note(L10n.string(.paywallRenewalNote), NyxTypography.bodySmall)
          PaywallLegalLinks()
        }
      }
      .floatingBottomAction(isVisible: showsBuy(state) || canContinueFree) { actions(state) }
      .modalBlur(isRedeeming || state.answer != nil || viewModel.showsStoreUnavailable)

      // Nothing closes it but Continue, or the plans the store sends meanwhile
      if viewModel.showsStoreUnavailable {
        InfoModal(
          isVisible: true,
          title: L10n.string(.paywallStoreUnavailableTitle),
          message: L10n.string(.paywallStoreUnavailableMessage, "App Store"),
          primaryButtonText: L10n.string(.pinEntryContinue),
          onPrimaryClick: {
            viewModel.onContinueFree()
            onBack()
          },
          onDismiss: {}, isDismissible: false,
          icon: .infoCircle, iconUsesContentColor: true)
      }

      if let answer = state.answer {
        InfoModal(
          isVisible: true,
          title: L10n.string(
            answer == .nothingToRestore ? .subscriptionNothingToRestoreTitle : .paywallTitle),
          message: SubscriptionCopy.notice(answer),
          primaryButtonText: L10n.string(.verifyLinkOk),
          onPrimaryClick: viewModel.onAnswerDismissed,
          onDismiss: viewModel.onAnswerDismissed,
          icon: .infoCircle, iconUsesContentColor: true)
      }

      if isRedeeming {
        RedeemCodeSheet(
          viewModel: redeemCode, onRedeemed: viewModel.onCodeRedeemed,
          onDismiss: { isRedeeming = false })
      }
    }
    .toolbar(.hidden, for: .navigationBar)
    .accessibilityAction(.escape) { if viewModel.reason != .setup { leave() } }
    .onAppear { viewModel.onAppear() }
    .onDisappear { viewModel.onDisappear() }
    .task { await viewModel.followSubscription() }
    .onChange(of: state.isDone) { _, done in
      if done { leave() }
    }
  }

  /// Leaves for good: what the screen still waits for stops first.
  private func leave() {
    viewModel.onLeave()
    onBack()
  }

  private var canContinueFree: Bool { viewModel.reason == .setup || viewModel.reason == .arrival }

  private func showsBuy(_ state: SubscriptionUiState) -> Bool {
    state.status?.isLinked != true && !state.offers.isEmpty
  }

  private func actions(_ state: SubscriptionUiState) -> some View {
    VStack(spacing: NyxDimensions.buttonGap) {
      if showsBuy(state) {
        GlassButton(
          viewModel.reason == .change
            ? L10n.string(.subscriptionChangePlan)
            : SubscriptionCopy.buyLabel(
              trial: state.selectedOffer?.trialEligible == true,
              boughtBefore: state.status?.boughtBefore == true),
          size: .large, fillsWidth: true,
          enabled: !state.isWorking && !state.isPending, icon: nil,
          fitsOneLine: true,
          action: viewModel.onBuy)
      }
      if canContinueFree {
        FlatButton(
          L10n.string(state.isPending ? .pinEntryContinue : .paywallContinueFree),
          size: .medium, fillsWidth: true
        ) {
          viewModel.onContinueFree()
          onBack()
        }
      }
    }
  }

  private var storeUnavailableCard: some View {
    SettingsCard {
      HStack(alignment: .top, spacing: NyxDimensions.spacingMedium) {
        NyxIconView(icon: .infoCircle)
          .foregroundStyle(theme.colorScheme.onBackground)
        Text(L10n.string(.paywallStoreUnavailableCard, "App Store"))
          .settingsTextStyle(NyxTypography.bodyMedium)
          .foregroundStyle(theme.colorScheme.onBackground)
          .frame(maxWidth: .infinity, alignment: .leading)
      }
      .padding(NyxDimensions.paddingMedium)
      .accessibilityElement(children: .combine)
    }
  }

  private func note(_ text: String, _ style: NyxTextStyle, alpha: Float = 0.6) -> some View {
    Text(text)
      .settingsTextStyle(style)
      .foregroundStyle(theme.colorScheme.onBackground.copy(alpha: alpha))
  }

  private func offers(_ state: SubscriptionUiState) -> some View {
    SettingsCard {
      VStack(spacing: 0) {
        ForEach(state.offers) { offer in
          ChoiceRow(
            label: SubscriptionCopy.offerLabel(offer),
            description: offer.trialEligible ? L10n.string(.paywallTrialNote) : nil,
            isSelected: offer.id == state.selectedOfferId
          ) {
            viewModel.onOfferSelected(offer.id)
          }
        }
      }
      .accessibilityElement(children: .contain)
    }
  }

  private func alreadySubscribed(_ state: SubscriptionUiState) -> some View {
    SettingsSection(title: L10n.string(.paywallHaveOne)) {
      SettingsRow(
        label: L10n.string(.paywallRestore), onClick: viewModel.onRestore, onClickLabel: "",
        showChevron: false)
      if state.status?.isLinked != true {
        SettingsRow(label: redeemCode.title, onClick: { isRedeeming = true }, onClickLabel: "")
      }
      if state.status?.isLinked != true, state.status?.isLifetime != true {
        SettingsRow(
          label: L10n.string(.subscriptionRedeemStoreCode), onClick: viewModel.onRedeemStoreCode,
          onClickLabel: "")
      }
    }
  }
}
