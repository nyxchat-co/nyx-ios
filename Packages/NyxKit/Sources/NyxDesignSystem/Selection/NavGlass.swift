import SwiftUI

/// The frosted glass of the bottom navigation bar: the content behind blurred under a faint
/// tint of the text colour. The selection panels at the bottom of a screen share it.
public struct NavGlass: View {
  public static let tintAlpha: Float = 0.05

  private let shape: AnyShape

  public init(shape: AnyShape = AnyShape(Rectangle())) {
    self.shape = shape
  }

  public static var topRounded: AnyShape {
    let radius = NyxDimensions.modalCornerRadius
    return AnyShape(
      UnevenRoundedRectangle(
        topLeadingRadius: radius, bottomLeadingRadius: 0, bottomTrailingRadius: 0,
        topTrailingRadius: radius))
  }

  public var body: some View {
    Color.clear.glassFill(in: shape, rim: false)
  }
}
