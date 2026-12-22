import SwiftUI

private struct MessageTextScaleKey: EnvironmentKey {
  static let defaultValue: CGFloat = 1
}

extension EnvironmentValues {
  /// The multiplier on the size of message text, from the user's message text size. The chat
  /// provides it, and the picker's sample its own; 1 elsewhere. Dynamic Type applies on top.
  public var messageTextScale: CGFloat {
    get { self[MessageTextScaleKey.self] }
    set { self[MessageTextScaleKey.self] = newValue }
  }
}

extension NyxTextStyle {
  /// This style with its size and line height multiplied by `factor`.
  public func scaled(by factor: CGFloat) -> NyxTextStyle {
    var style = self
    style.fontSize *= factor
    style.lineHeight *= factor
    return style
  }
}
