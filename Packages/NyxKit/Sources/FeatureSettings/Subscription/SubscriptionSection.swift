import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI

/// Settings, Subscription: the plan, how it bills, the day it renews or ends, and what is left of
/// the month, with the App Store's own screen to manage it and the codes to redeem.
struct SubscriptionSection: View {
  let status: SubscriptionStatus
  /// The name of the row that takes a code; nil leaves the row out.
  let redeemTitle: String?
  let actions: SettingsActions

  @Environment(\.nyxTheme) private var theme
  @Environment(\.locale) private var locale

  var body: some View {
    VStack(alignment: .leading, spacing: NyxDimensions.spacingSmall) {
      if status.tier == .ended {
        Text(L10n.string(.subscriptionEndedBanner))
          .settingsTextStyle(NyxTypography.bodyMedium)
          .foregroundStyle(theme.colorScheme.onBackground)
      }
      if let usedUp = SubscriptionCopy.monthUsedUp(status, locale: locale) {
        Text(usedUp)
          .settingsTextStyle(NyxTypography.bodyMedium)
          .foregroundStyle(theme.colorScheme.onBackground)
      }
      if status.lifetimeBeside {
        Text(L10n.string(.subscriptionLifetimeStillRenews))
          .settingsTextStyle(NyxTypography.bodyMedium)
          .foregroundStyle(theme.colorScheme.onBackground)
      }
      SettingsSection(title: L10n.string(.subscriptionSection)) {
        ForEach(Array(rows.enumerated()), id: \.offset) { index, row in
          if index > 0 { SettingsSectionDivider() }
          row
        }
      }
    }
  }

  private var rows: [AnyView] {
    var rows = [fact(L10n.string(.subscriptionPlan), SubscriptionCopy.plan(status))]
    if let billing = status.billing {
      rows.append(fact(L10n.string(.subscriptionBilling), SubscriptionCopy.billing(billing)))
    }
    if let date = status.date {
      rows.append(
        fact(
          SubscriptionCopy.dateLabel(date.kind), SubscriptionCopy.day(date.day, locale: locale),
          supporting: SubscriptionCopy.daysLeft(date.daysLeft)))
    }
    if status.paymentIssue {
      rows.append(fact(L10n.string(.subscriptionPayment), L10n.string(.subscriptionPaymentProblem)))
    }
    if status.plan == .activation, status.tier != .ended {
      rows.append(fact(L10n.string(.subscriptionPaidWith), L10n.string(.subscriptionPaidByCode)))
    }
    if status.plan == .familyMember {
      rows.append(
        fact(L10n.string(.subscriptionPaidBy), L10n.string(.subscriptionFamilyOrganiser)))
    }
    if status.isLinked {
      rows.append(fact(L10n.string(.subscriptionManagedOn), L10n.string(.subscriptionMainDevice)))
    }
    if status.showsTokensLeft {
      rows.append(fact(L10n.string(.subscriptionTokensLeft), String(status.tokensLeft)))
    }
    if opensPlans {
      let label = SubscriptionCopy.buyLabel(trial: false, boughtBefore: status.boughtBefore)
      rows.append(action(label, actions.onSubscription))
    }
    if status.plan == .family {
      rows.append(
        action(
          L10n.string(.familyTitle), actions.onFamilyCodes,
          value: status.familyCodes.map(SubscriptionCopy.familyCodes)))
    }
    if status.canChangePlan {
      rows.append(action(L10n.string(.subscriptionChangePlan), actions.onChangePlan))
    }
    if status.plan?.isFromStore == true, !status.canSubscribe, !status.isLinked {
      rows.append(action(L10n.string(.subscriptionManage), actions.onManageSubscription))
    }
    // With Subscribe on show the paywall offers the code; without it this row is the only way in
    if let redeemTitle, !status.isLinked, !status.isLifetime, !opensPlans {
      rows.append(action(redeemTitle, actions.onRedeemCodeClick))
    }
    if !status.isLinked, !status.isLifetime {
      rows.append(
        action(L10n.string(.subscriptionRedeemStoreCode), actions.onRedeemStoreCodeClick))
    }
    return rows
  }

  private var opensPlans: Bool {
    !status.isLinked && !status.isLifetime && (status.canSubscribe || status.tier != .active)
  }

  private func fact(_ label: String, _ value: String, supporting: String? = nil) -> AnyView {
    AnyView(
      SettingsRow(
        label: label, onClick: {}, onClickLabel: "", supportingText: supporting, value: value,
        enabled: false, showChevron: false))
  }

  private func action(_ label: String, _ onClick: @escaping () -> Void, value: String? = nil)
    -> AnyView
  {
    AnyView(SettingsRow(label: label, onClick: onClick, onClickLabel: "", value: value))
  }
}
