import NyxL10n
import SwiftUI

/// The app's main call to action: a white pill with dark text and an icon,
/// inside a 4 point glass ring. Disabled, it is a grey pill with faded text and icon, the size of
/// the white one, and takes no taps.
///
/// `image`, an image of the app's own (Android's `iconRes`), takes the place of `icon` and draws
/// 24 points square. `iconSize` sets the side of `icon` where the size of the button does not.
/// Only the white pill takes taps, not the glass ring around it.
/// `contentDescription` labels an icon-only button, whose `text` is empty; a button with text is
/// read by its text.
///
/// `size` fixes the height, label style and padding. `fitsOneLine` shrinks the label to one line
/// that fits the width the button is given, for a button that has a fixed share of a row.
public struct GlassButton: View {
  @Environment(\.nyxTheme) private var theme

  let text: String
  let fillsWidth: Bool
  let enabled: Bool
  let icon: NyxIcon?
  let image: Image?
  let customIconSize: CGFloat?
  let size: ButtonSize
  let isRound: Bool
  let contentDescription: String?
  let fitsOneLine: Bool
  let fill: NyxColor?
  let onFill: NyxColor?
  let action: () -> Void

  /// `fill` and `onFill` recolour the white pill and its content, for a destructive confirm: the
  /// ring stays the glass one.
  public init(
    _ text: String,
    size: ButtonSize,
    fillsWidth: Bool = false,
    enabled: Bool = true,
    icon: NyxIcon? = .arrowNarrowRight,
    image: Image? = nil,
    iconSize: CGFloat? = nil,
    isRound: Bool = false,
    contentDescription: String? = nil,
    fitsOneLine: Bool = false,
    fill: NyxColor? = nil,
    onFill: NyxColor? = nil,
    action: @escaping () -> Void
  ) {
    self.fill = fill
    self.onFill = onFill
    self.text = text
    self.fillsWidth = fillsWidth
    self.enabled = enabled
    self.icon = icon
    self.image = image
    self.customIconSize = iconSize
    self.size = size
    self.isRound = isRound
    self.contentDescription = contentDescription
    self.fitsOneLine = fitsOneLine
    self.action = action
  }

  private var iconSize: CGFloat {
    customIconSize ?? (text.isEmpty ? NyxDimensions.iconSizeMedium : size.iconSize)
  }

  /// The pill inside the ring: padded around its content, or a square of the button's height less
  /// the ring when round.
  private func pill<Content: View>(_ content: Content) -> some View {
    let side = size.height - 2 * NyxDimensions.buttonRingInset
    return
      content
      .padding(.horizontal, isRound ? 0 : size.horizontalPadding)
      .padding(.vertical, isRound ? 0 : size.verticalPadding)
      .frame(width: isRound ? side : nil, height: isRound ? side : nil)
      .frame(maxWidth: fillsWidth ? .infinity : nil)
  }

  public var body: some View {
    // Every shape here is a capsule: the ring and the grey pill are RoundedCornerShape(50.dp), the
    // white pill RoundedCornerShape(48.dp), and with `isRound` both are CircleShape, which Compose
    // draws as a 50 % rounded rectangle, a capsule on a box that is not square. They differ only
    // on a button over 96 points tall.
    if enabled {
      Button(action: action) {
        pill(content(color: onFill ?? theme.colors.onContent))
          .background(fill ?? theme.colors.content, in: Capsule())
          .contentShape(Rectangle().inset(by: -size.hitSlop))
      }
      // ripple(color = onContent.copy(alpha = 0.08f), bounded = true): the ripple replaces the
      // alpha with its pressed alpha.
      .buttonStyle(
        NyxPressStyle(color: onFill ?? theme.colors.onContent, shape: AnyShape(Capsule()))
      )
      .accessibilityLabelIfPresent(contentDescription)
      .padding(NyxDimensions.buttonRingInset)
      .glassRing(in: Capsule())
    } else {
      Button(action: action) {
        pill(content(color: theme.colors.content.copy(alpha: 0.25)))
          .grayFill(in: Capsule(), tone: .muted)
      }
      .buttonStyle(UnstyledButtonStyle())
      .disabled(true)
      .accessibilityLabelIfPresent(contentDescription)
      .padding(NyxDimensions.buttonRingInset)
    }
  }

  private func content(color: NyxColor) -> some View {
    HStack(spacing: 0) {
      if !text.isEmpty {
        Text(text)
          .nyxTextStyle(fitsOneLine ? size.textStyle.autoSized(size.fitAutoSize) : size.textStyle)
          .textAutoSize(fitsOneLine ? size.fitAutoSize : nil)
        if icon != nil || image != nil {
          Spacer().frame(width: NyxDimensions.buttonIconGap)
        }
      }
      if let image {
        image
          .resizable()
          .scaledToFit()
          .frame(width: iconSize, height: iconSize)
          .accessibilityHidden(true)
      } else if let icon {
        NyxIconView(icon: icon, size: iconSize)
      }
    }
    .foregroundStyle(color)
  }
}

extension View {
  /// Labels this view for VoiceOver with `label` when there is one, and leaves it as it is
  /// otherwise.
  @ViewBuilder
  func accessibilityLabelIfPresent(_ label: String?) -> some View {
    if let label {
      accessibilityLabel(label)
    } else {
      self
    }
  }
}

#Preview("GlassButton") {
  VStack(spacing: NyxDimensions.spacingMedium) {
    GlassButton(L10n.string(.welcomeSetUp), size: .large) {}
    GlassButton(L10n.string(.welcomeSetUp), size: .medium, enabled: false) {}
    GlassButton(L10n.string(.welcomeSetUp), size: .small, fillsWidth: true) {}
    GlassButton(
      "",
      size: .large,
      icon: .messageCirclePlus,
      iconSize: 32,
      isRound: true,
      contentDescription: L10n.string(.contentDescNewConversation)
    ) {}
    GlassButton(
      "",
      size: .small,
      icon: .messageCircle,
      isRound: true,
      contentDescription: L10n.string(.contentDescNewConversation)
    ) {}
  }
  .padding(NyxDimensions.contentPaddingHorizontal)
  .frame(maxWidth: .infinity, maxHeight: .infinity)
  .background(NyxPalette.dark.background)
  .nyxTheme()
}
