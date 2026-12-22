import CoreGraphics

/// The four sizes of `GlassButton` and `FlatButton`. `height` is the whole control, glass ring
/// included, and equals `textStyle.lineHeight + 2 * verticalPadding + 2 * buttonRingInset`.
public enum ButtonSize: CaseIterable, Sendable {
  case large
  case medium
  case small
  case chip

  public var height: CGFloat {
    switch self {
    case .large: NyxDimensions.buttonHeightLarge
    case .medium: NyxDimensions.buttonHeightMedium
    case .small: NyxDimensions.buttonHeightSmall
    case .chip: NyxDimensions.chipHeight + NyxDimensions.buttonRingInset * 2
    }
  }

  public var textStyle: NyxTextStyle {
    switch self {
    case .large: NyxTypography.buttonLabelLarge
    case .medium: NyxTypography.buttonLabelMedium
    case .small: NyxTypography.buttonLabelSmall
    case .chip: NyxTypography.titleMedium.merging(fontSize: .ui(16), lineHeight: .ui(20))
    }
  }

  public var horizontalPadding: CGFloat {
    switch self {
    case .large: NyxDimensions.buttonPaddingHorizontalLarge
    case .medium: NyxDimensions.buttonPaddingHorizontalMedium
    case .small: NyxDimensions.buttonPaddingHorizontalSmall
    case .chip: NyxDimensions.chipHorizontalPadding
    }
  }

  public var verticalPadding: CGFloat {
    switch self {
    case .large: NyxDimensions.buttonPaddingVerticalLarge
    case .medium: NyxDimensions.buttonPaddingVerticalMedium
    case .small: NyxDimensions.buttonPaddingVerticalSmall
    case .chip: NyxDimensions.chipVerticalPadding
    }
  }

  public var iconSize: CGFloat {
    switch self {
    case .large, .medium: NyxDimensions.iconSizeMedium
    case .small, .chip: NyxDimensions.iconSizeSmall
    }
  }

  public var minTextSize: CGFloat {
    switch self {
    case .large, .medium, .small: NyxTypography.buttonLabelMinSize
    case .chip: NyxTypography.chipLabelMinSize
    }
  }
}

extension ButtonSize {
  /// The padding, above and below the label, inside the visible fill of every variant: the white
  /// pill, the disabled one and the grey one all draw the same fill, `height` less the ring's room.
  var fillVerticalInset: CGFloat {
    verticalPadding
  }

  /// The room a tap may miss by above and below, so a control shorter than the touch target still
  /// has one.
  public var hitSlop: CGFloat {
    max(0, (NyxDimensions.minTouchTarget - height) / 2)
  }

  /// The shrink range of a label that fits one line: its style's size down to `minTextSize`.
  var fitAutoSize: TextAutoSize {
    TextAutoSize(minFontSize: minTextSize, maxFontSize: textStyle.fontSize, stepSize: 0.5)
  }
}
