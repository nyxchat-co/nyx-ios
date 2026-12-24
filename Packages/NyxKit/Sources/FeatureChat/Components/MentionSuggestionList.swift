import NyxDesignSystem
import NyxDomain
import NyxL10n
import SwiftUI

/// The members offered above the composer while the field ends in `@` and a query: a row each, as
/// the member picker draws one, without its check, since a tap takes the member at once. A line
/// says so when no member answers to the query.
struct MentionSuggestionList: View {
  let members: [GroupMember]
  let onPick: (GroupMember) -> Void
  @Environment(\.nyxTheme) private var theme

  var body: some View {
    VStack(spacing: 0) {
      if members.isEmpty {
        Text(L10n.string(.mentionUnknownMember))
          .nyxTextStyle(NyxTypography.bodySmall)
          .foregroundStyle(theme.colorScheme.onSurface.copy(alpha: 0.6))
          .frame(maxWidth: .infinity, alignment: .leading)
          .padding(.horizontal, NyxDimensions.paddingMedium)
          .padding(.vertical, NyxDimensions.spacingSmall)
      }
      ForEach(members, id: \.groupDid) { member in
        SelectablePickerRow(
          name: member.shownName, isSelected: false, accessibilityState: "",
          accessibilityAction: "",
          horizontalPadding: NyxDimensions.paddingMedium, showsMark: false,
          onToggle: { onPick(member) }
        ) {
          AvatarImage(
            name: member.shownName, seed: member.avatarSeed, picture: member.picture,
            size: NyxDimensions.avatarSizeListItem,
            contentDescription: nil)
        }
      }
    }
    .padding(.vertical, NyxDimensions.spacingSmall)
    .accessibilityElement(children: .contain)
    .accessibilityLabel(L10n.string(.mentionSuggestionsA11y))
  }
}
