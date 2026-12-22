import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI

/// What Free can do beside what a subscription can do, and the note under it.
struct SubscriptionCompare: View {
  private struct Line {
    let label: L10nKey
    let free: Bool
  }

  private static let lines = [
    Line(label: .paywallCompareReply, free: true),
    Line(label: .paywallCompareAnswer, free: true),
    Line(label: .paywallCompareStart, free: false),
    Line(label: .paywallCompareGroup, free: false),
  ]

  /// Every reason shows it but a plan change and a linked device.
  static func isShown(reason: PaywallReason, isLinked: Bool) -> Bool {
    !isLinked && reason != .change
  }

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    let freeName = L10n.string(.subscriptionPlanFree)
    let paidName = L10n.string(.paywallTitle)
    VStack(alignment: .leading, spacing: NyxDimensions.spacingXSmall) {
      SettingsCard {
        Grid(
          horizontalSpacing: NyxDimensions.spacingSmall, verticalSpacing: NyxDimensions.spacingSmall
        ) {
          GridRow {
            Color.clear.frame(height: 0)
            head(freeName)
            head(paidName)
          }
          .accessibilityHidden(true)
          ForEach(Self.lines, id: \.label) { line in
            let label = L10n.string(line.label)
            GridRow {
              Text(label)
                .settingsTextStyle(NyxTypography.bodyMedium)
                .foregroundStyle(theme.colorScheme.onSurface)
                .frame(maxWidth: .infinity, alignment: .leading)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel(
                  [label, line.free ? freeName : nil, paidName].compactMap { $0 }.joined(
                    separator: ", "))
              mark(line.free)
              mark(true)
            }
          }
        }
        .padding(.horizontal, NyxDimensions.settingsRowHorizontalPadding)
        .padding(.vertical, NyxDimensions.settingsRowVerticalPadding)
      }
      Text(L10n.string(.paywallCompareNote))
        .settingsTextStyle(NyxTypography.bodySmall)
        .foregroundStyle(theme.colorScheme.onBackground.copy(alpha: 0.6))
    }
  }

  private func head(_ name: String) -> some View {
    Text(name)
      .settingsTextStyle(NyxTypography.bodySmall)
      .foregroundStyle(theme.colorScheme.onSurface.copy(alpha: SettingsDefaults.supportingAlpha))
      .lineLimit(1)
      .fixedSize(horizontal: true, vertical: false)
      .frame(minWidth: NyxDimensions.iconSizeMedium + NyxDimensions.spacingSmall)
  }

  @ViewBuilder
  private func mark(_ yes: Bool) -> some View {
    Group {
      if yes {
        NyxIconView(icon: .check, size: NyxDimensions.iconSizeSmall)
          .foregroundStyle(theme.colorScheme.onSurface)
      } else {
        Text("\u{2013}")
          .settingsTextStyle(NyxTypography.bodyMedium)
          .foregroundStyle(
            theme.colorScheme.onSurface.copy(alpha: SettingsDefaults.supportingAlpha))
      }
    }
    .accessibilityHidden(true)
  }
}
