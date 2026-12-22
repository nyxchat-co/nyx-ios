import NyxDomain
import NyxL10n
import SwiftUI

/// A tab of the New Contact screen: Contacts, Scan code or Generate
/// code. It draws as `FilterButton` does, a `GlassButton` without an icon while selected and a pill
/// of white at 0.1 otherwise, but the unselected text keeps the selected one's letter spacing.
///
/// The button fills the width it is given (Android's `weight(1f)` in the row of tabs), and a
/// label too long for it shrinks to one line.
///
/// A tap calls `onClick` with the button's filter. VoiceOver reads a selected tab as selected,
/// which Android does not say.
public struct ContactFilterButton: View {
  @Environment(\.nyxTheme) private var theme
  /// An unselected tab's text: Bricolage Grotesque 16 at -0.8 in the ambient style.
  static let unselectedTextStyle = ComponentTextStyles.ambient.merging(
    fontFamily: .bricolageGrotesque,
    fontWeight: .normal,
    fontSize: .ui(16),
    letterSpacing: .ui(-0.8)
  )

  let filter: ContactFilter
  let isSelected: Bool
  let onClick: (ContactFilter) -> Void

  public init(
    filter: ContactFilter, isSelected: Bool, onClick: @escaping (ContactFilter) -> Void
  ) {
    self.filter = filter
    self.isSelected = isSelected
    self.onClick = onClick
  }

  /// The name of `filter`'s tab.
  static func labelKey(_ filter: ContactFilter) -> L10nKey {
    switch filter {
    case .contacts: return .contactFilterContacts
    case .scanCode: return .contactFilterScanCode
    case .generateCode: return .contactFilterGenerateCode
    }
  }

  public var body: some View {
    let text = L10n.string(Self.labelKey(filter))
    if isSelected {
      GlassButton(
        text,
        size: .chip,
        fillsWidth: true,
        icon: nil,
        fitsOneLine: true
      ) { onClick(filter) }
      .accessibilityAddTraits(.isSelected)
    } else {
      // The clickable sits after the background, so its ripple is the pill's rectangle.
      Button(action: { onClick(filter) }) {
        Text(text)
          .nyxTextStyle(Self.unselectedTextStyle.autoSized(ButtonSize.chip.fitAutoSize))
          .textAutoSize(ButtonSize.chip.fitAutoSize)
          .foregroundStyle(theme.colors.contentSecondary)
          .padding(.horizontal, ButtonSize.chip.horizontalPadding)
          .padding(.vertical, ButtonSize.chip.verticalPadding)
          .frame(maxWidth: .infinity)
          .grayFill(in: Capsule(), tone: .muted)
          .contentShape(Rectangle().inset(by: -ButtonSize.chip.hitSlop))
      }
      .buttonStyle(NyxPressStyle())
      .padding(NyxDimensions.buttonRingInset)
    }
  }
}

#Preview("ContactFilterButton") {
  EqualWidthRow(spacing: .ui(8), verticalAlignment: .center) {
    ForEach(ContactFilter.allCases, id: \.self) { filter in
      ContactFilterButton(filter: filter, isSelected: filter == .contacts) { _ in }
    }
  }
  .padding(.horizontal, .ui(20))
  .frame(maxWidth: .infinity, maxHeight: .infinity)
  .background(NyxPalette.dark.background)
  .nyxTheme()
}
