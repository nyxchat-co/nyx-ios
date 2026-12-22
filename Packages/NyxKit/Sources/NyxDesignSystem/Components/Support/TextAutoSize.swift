import CoreGraphics
import SwiftUI

/// Compose's `TextAutoSize.StepBased(minFontSize, maxFontSize, stepSize)`: a text drawn in one line
/// at the largest size between `maxFontSize` and `minFontSize` at which it fits the width it is
/// given, and cut off with an ellipsis at `minFontSize` when it does not fit even then.
///
/// SwiftUI scales the text continuously, where Compose steps by `stepSize`, so the text can come
/// out up to one step larger than Compose's (docs/parity.md).
public struct TextAutoSize: Hashable, Sendable {
  public let minFontSize: CGFloat
  public let maxFontSize: CGFloat
  public let stepSize: CGFloat

  public init(minFontSize: CGFloat, maxFontSize: CGFloat, stepSize: CGFloat) {
    precondition(
      stepSize > 0 && 0 < minFontSize && minFontSize <= maxFontSize,
      "a step is above 0 and the sizes are positive, min not above max")
    self.minFontSize = minFontSize
    self.maxFontSize = maxFontSize
    self.stepSize = stepSize
  }

  /// The smallest scale of the text drawn at `maxFontSize`: `minFontSize` over it.
  public var minimumScaleFactor: CGFloat { minFontSize / maxFontSize }
}

extension NyxTextStyle {
  /// This style at the largest size `autoSize` allows, the size an auto-sized `Text` starts from.
  public func autoSized(_ autoSize: TextAutoSize) -> NyxTextStyle {
    merging(fontSize: autoSize.maxFontSize)
  }
}

extension View {
  /// Draws this text in one line that shrinks to fit the width it is given, as a Compose `Text`
  /// with `maxLines = 1` and `autoSize` does; without `autoSize` the text is left as it is.
  @ViewBuilder
  public func textAutoSize(_ autoSize: TextAutoSize?) -> some View {
    if let autoSize {
      lineLimit(1).minimumScaleFactor(autoSize.minimumScaleFactor)
    } else {
      self
    }
  }
}
