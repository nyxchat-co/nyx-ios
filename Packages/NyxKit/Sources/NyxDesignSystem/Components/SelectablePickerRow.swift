import SwiftUI

/// One row of a multi-select picker: a leading avatar, the name with an optional caption under
/// it, and the `SelectionMark` on the trailing edge. The whole row is the toggle target, at least
/// `minTouchTarget` tall, read as one selectable button.
///
/// A row with `isEnabled` false is inert and shows no mark; `accessibilityState` is what it speaks
/// as its value, and `accessibilityAction` what a tap does.
public struct SelectablePickerRow<Avatar: View>: View {
  @Environment(\.nyxTheme) private var theme

  let name: String
  let caption: String?
  let captionIsError: Bool
  let isSelected: Bool
  let isEnabled: Bool
  let accessibilityState: String
  let accessibilityAction: String
  let horizontalPadding: CGFloat
  let showsMark: Bool
  let onToggle: () -> Void
  let avatar: Avatar

  public init(
    name: String,
    caption: String? = nil,
    captionIsError: Bool = false,
    isSelected: Bool,
    isEnabled: Bool = true,
    accessibilityState: String,
    accessibilityAction: String,
    horizontalPadding: CGFloat = NyxDimensions.contentPaddingHorizontal,
    showsMark: Bool = true,
    onToggle: @escaping () -> Void,
    @ViewBuilder avatar: () -> Avatar
  ) {
    self.name = name
    self.caption = caption
    self.captionIsError = captionIsError
    self.isSelected = isSelected
    self.isEnabled = isEnabled
    self.accessibilityState = accessibilityState
    self.accessibilityAction = accessibilityAction
    self.horizontalPadding = horizontalPadding
    self.showsMark = showsMark
    self.onToggle = onToggle
    self.avatar = avatar()
  }

  public var body: some View {
    let onSurface = theme.colorScheme.onSurface
    Button(action: onToggle) {
      HStack(spacing: NyxDimensions.listItemSpacing) {
        avatar

        VStack(alignment: .leading, spacing: NyxDimensions.textGapTight) {
          Text(name)
            .nyxTextStyle(NyxTypography.titleMedium)
            .foregroundStyle(onSurface.copy(alpha: isEnabled ? 1 : 0.5))
            .lineLimit(1)
            .truncationMode(.tail)

          if let caption {
            Text(caption)
              .nyxTextStyle(NyxTypography.bodySmall)
              .foregroundStyle(captionIsError ? theme.colors.errorText : onSurface.copy(alpha: 0.5))
              .lineLimit(2)
              .truncationMode(.tail)
          }
        }
        .frame(maxWidth: .infinity, alignment: .leading)

        if isEnabled && showsMark {
          SelectionMark(selected: isSelected)
        }
      }
      .padding(.horizontal, horizontalPadding)
      .padding(.vertical, NyxDimensions.listItemVerticalPadding)
      .frame(minHeight: NyxDimensions.minTouchTarget)
      .background(
        isSelected ? onSurface.copy(alpha: 0.05).color : Color.clear,
        in: RoundedRectangle(cornerRadius: NyxDimensions.cornerRadiusXLarge, style: .circular)
      )
      .contentShape(Rectangle())
    }
    .buttonStyle(NyxPressStyle())
    .disabled(!isEnabled)
    .accessibilityElement(children: .ignore)
    .accessibilityLabel(name)
    .accessibilityValue(accessibilityState)
    .accessibilityHint(isEnabled ? accessibilityAction : "")
    .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
  }
}
