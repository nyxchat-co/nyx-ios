import SwiftUI

/// The Nyx logo, the three stars of the drawable `logo` (`res/drawable/logo.xml`), filled with the
/// foreground style, as Android tints it with a `ColorFilter`. It fits its frame and keeps its
/// square shape; the welcome and login screens draw it 50 points square.
///
/// It is decorative and hidden from VoiceOver: the "Nyx" beside it says the name.
public struct NyxLogo: View {
  /// The drawable's viewport, 80 by 80.
  static let viewport = CGSize(width: 80, height: 80)

  /// The `android:pathData` of the drawable's three paths: the large star, the small star at the
  /// bottom left and the small star at the top right.
  static let pathData = [
    "M57.749,41.819L61.264,57.011L69.458,43.744L63.372,58.101L77.799,52.183L64.437,60.222"
      + "L79.587,63.914L64.052,62.563L74.138,74.456L62.364,64.232L63.534,79.781L60.018,64.589"
      + "L51.825,77.856L57.91,63.499L43.483,69.416L56.845,61.379L41.695,57.686L57.23,59.037L0,0"
      + "L58.918,57.368L57.749,41.819Z",
    "M12.641,48L13.921,58.583L23.726,54.4L15.201,60.8L23.726,67.2L13.921,63.017L12.641,73.6"
      + "L11.361,63.017L1.556,67.2L10.081,60.8L1.556,54.4L11.361,58.583L12.641,48Z",
    "M60.641,0L61.921,10.583L71.726,6.4L63.201,12.8L71.726,19.2L61.921,15.017L60.641,25.6"
      + "L59.361,15.017L49.556,19.2L58.081,12.8L49.556,6.4L59.361,10.583L60.641,0Z",
  ]

  public init() {}

  public var body: some View {
    ZStack {
      ForEach(Self.pathData, id: \.self) { data in
        VectorPath(data, viewport: Self.viewport)
          .fill(.foreground)
      }
    }
    .aspectRatio(1, contentMode: .fit)
    .accessibilityHidden(true)
  }
}

#Preview("NyxLogo") {
  NyxLogo()
    .frame(width: .ui(50), height: .ui(50))
    .foregroundStyle(NyxPalette.dark.content)
    .frame(maxWidth: .infinity, maxHeight: .infinity)
    .background(NyxPalette.dark.background)
    .nyxTheme()
}
