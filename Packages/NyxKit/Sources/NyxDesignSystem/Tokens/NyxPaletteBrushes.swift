extension NyxPalette {
  /// `accentStops` as one diagonal gradient, which `NyxColors.accentBrush` is in `NyxColors.kt`.
  public var accentBrush: NyxGradient { Self.diagonal(accentStops) }

  /// `glassRimStops` as one diagonal gradient.
  public var glassRim: NyxGradient { Self.diagonal(glassRimStops) }

  private static func diagonal(_ stops: [NyxColor]) -> NyxGradient {
    NyxGradient(
      colors: stops, start: NyxGradient.Point(x: 0, y: 0), end: NyxGradient.Point(x: 1, y: 1))
  }
}
