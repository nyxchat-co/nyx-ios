import SwiftUI

/// A small white checkmark in a glass ring, the look of `GlassButton` at the size of a selection
/// mark.
///
/// `contentDescription` defaults to nil: every caller so far draws it in a row that already says
/// it is selected, so a label here would say "selected" twice. Pass one only for a checkmark that
/// stands on its own.
public struct GlowCheckmark: View {
  /// The Gaussian sigma, in pixels, Skia blurs a `BlurMaskFilter` of `radius` pixels with
  /// (`SkBlurMask::ConvertRadiusToSigma`): 0.57735 × radius + 0.5. SwiftUI's `blur(radius:)` is
  /// given that sigma in points.
  static func sigma(forBlurRadius radius: CGFloat) -> CGFloat {
    radius > 0 ? 0.57735 * radius + 0.5 : 0
  }

  /// The white disc of the checkmark.
  public static let discSize: CGFloat = .ui(16)
  /// What the frame adds to the disc's diameter.
  public static let frameSize: CGFloat = .ui(8)

  let contentDescription: String?
  let icon: NyxIcon
  let iconSize: CGFloat
  let containerSize: CGFloat

  @Environment(\.nyxTheme) private var theme

  public init(
    contentDescription: String? = nil,
    icon: NyxIcon = .check,
    iconSize: CGFloat = .ui(11),
    containerSize: CGFloat = GlowCheckmark.discSize
  ) {
    self.contentDescription = contentDescription
    self.icon = icon
    self.iconSize = iconSize
    self.containerSize = containerSize
  }

  public var body: some View {
    // size(containerSize + frameSize): the ring takes 4 points around the white mark, as
    // GlassButton's.
    let outerSize = containerSize + Self.frameSize
    NyxIconView(icon: icon, size: iconSize, label: contentDescription)
      .foregroundStyle(theme.colors.onContent)
      .frame(width: containerSize, height: containerSize)
      .background(theme.colors.content, in: Capsule())
      .frame(width: outerSize, height: outerSize)
      // The ring of GlassButton, so the mark reads as one of the app's buttons on any background.
      .glassRing(in: Capsule())
  }
}

#Preview("GlowCheckmark") {
  HStack(spacing: NyxDimensions.spacingLarge) {
    GlowCheckmark()
    GlowCheckmark(iconSize: 14, containerSize: NyxDimensions.selectionIndicatorSize)
  }
  .frame(maxWidth: .infinity, maxHeight: .infinity)
  .background(NyxPalette.dark.background)
  .nyxTheme()
}
