import SwiftUI

/// The factor Dynamic Type scales a point by along the curve of a text style: 1 at the default
/// size.
///
/// `ScaledMetric` rounds a scaled value to a device pixel, so a factor taken from one point snaps
/// to thirds. This scales a large reference and divides it back, which keeps the factor exact.
@propertyWrapper
public struct NyxScale: DynamicProperty {
  private static let reference: CGFloat = 1000

  @ScaledMetric private var scaledReference: CGFloat

  public init(relativeTo style: Font.TextStyle) {
    _scaledReference = ScaledMetric(wrappedValue: Self.reference, relativeTo: style)
  }

  public var wrappedValue: CGFloat {
    scaledReference / Self.reference
  }
}
