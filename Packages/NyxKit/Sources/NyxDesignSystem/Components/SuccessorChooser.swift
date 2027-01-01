import NyxDomain
import NyxL10n
import SwiftUI

/// Who takes over a group (`docs/protocols/groups.md`, "Handing the group over"): the members who
/// can, one of them picked, or the word that nobody can. The sheet that leaves a group and the
/// delete of its chat ask it of the admin.
public struct SuccessorChooser: View {
  let choice: SuccessorChoice
  let alignment: TextAlignment
  let onChoose: (String) -> Void

  @Environment(\.nyxTheme) private var theme

  public init(
    choice: SuccessorChoice, alignment: TextAlignment = .leading,
    onChoose: @escaping (String) -> Void
  ) {
    self.choice = choice
    self.alignment = alignment
    self.onChoose = onChoose
  }

  public var body: some View {
    VStack(spacing: NyxDimensions.textGap) {
      if choice.candidates.isEmpty {
        text(.groupAdminNobody)
      } else {
        text(.groupAdminChoose)
        // A long list gives up height before the sheet's buttons do
        ShrinkingScroll(maxHeight: NyxDimensions.sheetListMaxHeight) {
          VStack(spacing: 0) {
            ForEach(choice.candidates, id: \.groupDid) { candidate in
              ChatTimerOption(
                label: candidate.name,
                isSelected: choice.chosen?.utf8.elementsEqual(candidate.groupDid.utf8) == true,
                onClick: { onChoose(candidate.groupDid) })
            }
          }
        }
        .accessibilityElement(children: .contain)
        .accessibilityLabel(L10n.string(.groupAdminChoose))
        if choice.someNotListed { text(.groupAdminUnlisted) }
      }
    }
  }

  private func text(_ key: L10nKey) -> some View {
    Text(L10n.string(key))
      .nyxTextStyle(NyxTypography.bodyMedium)
      .foregroundStyle(theme.colorScheme.onSurface.copy(alpha: 0.75))
      .multilineTextAlignment(alignment)
      .frame(maxWidth: .infinity, alignment: alignment == .center ? .center : .leading)
  }
}
