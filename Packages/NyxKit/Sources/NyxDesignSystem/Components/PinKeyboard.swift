import NyxL10n
import SwiftUI

/// A key of `PinKeyboard`: a digit or the backspace.
public enum PinKeyboardKey: Hashable, Sendable {
  case digit(Character)
  case backspace

  /// The keys row by row, top to bottom, as `PinKeyboard.kt` lays them out: 1 to 9 in three rows,
  /// then an empty slot, 0 and the backspace. The empty slot (nil) is where a pad with a
  /// `PinBiometryKey` draws it, and a blank space the size of a key otherwise.
  public static let rows: [[PinKeyboardKey?]] = [
    [.digit("1"), .digit("2"), .digit("3")],
    [.digit("4"), .digit("5"), .digit("6")],
    [.digit("7"), .digit("8"), .digit("9")],
    [nil, .digit("0"), .backspace],
  ]

  /// The accessibility identifier of the key, the Android test tag (`NyxTestTags.pinKey(_:)` and
  /// `NyxTestTags.pinKeyBackspace`), for the UI tests.
  public var accessibilityIdentifier: String {
    switch self {
    case .digit(let digit): return NyxTestTags.pinKey(String(digit))
    case .backspace: return NyxTestTags.pinKeyBackspace
    }
  }

  /// Hands a press of the key to the keyboard's callbacks: a digit to `onKeyPress` as a one
  /// character string, the backspace to `onBackspace`.
  public func press(onKeyPress: (String) -> Void, onBackspace: () -> Void) {
    switch self {
    case .digit(let digit): onKeyPress(String(digit))
    case .backspace: onBackspace()
    }
  }
}

/// The key in the keypad's empty slot that asks for Face ID or Touch ID, on the pads that offer it.
public struct PinBiometryKey {
  let icon: NyxIcon
  let label: String
  let action: () -> Void

  /// `label` is what VoiceOver says for the key.
  public init(icon: NyxIcon, label: String, action: @escaping () -> Void) {
    self.icon = icon
    self.label = label
    self.action = action
  }
}

/// The size of the keys and the gap between them (`PinKeypadMetrics` in `PinKeyboard.kt`): one
/// `keySize` for every key and one `gap` between keys, the same in every row.
public struct PinKeypadMetrics: Hashable, Sendable {
  public let keySize: CGFloat
  public let gap: CGFloat

  /// The columns and the rows of the keypad.
  static let columns = 3
  static let rows = 4

  /// The narrowest the gap between keys gets before the keys themselves shrink.
  static let minGap: CGFloat = .ui(12)

  /// The key size and the gap for the room a keypad has: `NyxDimensions.pinKeyMaxSize` and
  /// `pinKeyGap` whenever the four rows and three columns fit. In a shorter or narrower room the
  /// gaps close first, down to `minGap`, so the keys keep their full size as long as they can;
  /// past that the keys shrink, never below `minTouchTarget`. A dimension that is not bounded is
  /// `.infinity` and limits nothing.
  public static func fitting(maxWidth: CGFloat, maxHeight: CGFloat) -> PinKeypadMetrics {
    let across = fitting(maxWidth, count: columns)
    let down = fitting(maxHeight, count: rows)
    return PinKeypadMetrics(
      keySize: min(across.keySize, down.keySize), gap: min(across.gap, down.gap))
  }

  /// The key size and the gap that fit `count` keys in a row or a column `extent` long.
  private static func fitting(_ extent: CGFloat, count: Int) -> PinKeypadMetrics {
    let key = NyxDimensions.pinKeyMaxSize
    let keys = CGFloat(count)
    let gaps = CGFloat(count - 1)
    if extent >= key * keys + NyxDimensions.pinKeyGap * gaps {
      return PinKeypadMetrics(keySize: key, gap: NyxDimensions.pinKeyGap)
    }
    if extent >= key * keys + minGap * gaps {
      return PinKeypadMetrics(keySize: key, gap: (extent - key * keys) / gaps)
    }
    let shrunk = max((extent - minGap * gaps) / keys, NyxDimensions.minTouchTarget)
    return PinKeypadMetrics(keySize: shrunk, gap: minGap)
  }

  /// The font size of a digit on a key `keySize` wide, in proportion to the key: 28 on Figma's 72.
  static func digitSize(keySize: CGFloat) -> CGFloat {
    keySize * ComponentTextStyles.pinKey.fontSize / NyxDimensions.pinKeyMaxSize
  }

  /// The width and the height of the keypad drawn with these metrics.
  public var size: CGSize {
    CGSize(
      width: keySize * CGFloat(Self.columns) + gap * CGFloat(Self.columns - 1),
      height: keySize * CGFloat(Self.rows) + gap * CGFloat(Self.rows - 1))
  }
}

/// The on-screen PIN keypad of the lock and PIN setup screens: round glass keys
/// with a soft shadow below each, which size themselves from the room the keypad is given
/// (`PinKeypadMetrics`), so the parent may be short without a key losing its shape. It reports
/// keys only; the screen keeps the PIN and its length.
///
/// The room is the width and the height the parent proposes: a parent that measures its children
/// one after the other, as `ComposeColumn` does, gives the keypad the height the children above
/// it left.
public struct PinKeyboard: View {
  let onKeyPress: (String) -> Void
  let onBackspace: () -> Void
  let biometryKey: PinBiometryKey?

  public init(
    onKeyPress: @escaping (String) -> Void, onBackspace: @escaping () -> Void,
    biometryKey: PinBiometryKey? = nil
  ) {
    self.onKeyPress = onKeyPress
    self.onBackspace = onBackspace
    self.biometryKey = biometryKey
  }

  public var body: some View {
    PinKeypadLayout {
      ForEach(PinKeyboardKey.rows.indices, id: \.self) { row in
        ForEach(PinKeyboardKey.rows[row].indices, id: \.self) { column in
          if let key = PinKeyboardKey.rows[row][column] {
            PinKeyView(key: key) {
              key.press(onKeyPress: onKeyPress, onBackspace: onBackspace)
            }
          } else if let biometryKey {
            PinBiometryKeyView(key: biometryKey)
          } else {
            Color.clear
              .accessibilityHidden(true)
          }
        }
      }
    }
    // The dial pad reads 1-2-3 left to right in every language, like a phone's, as on Android
    .environment(\.layoutDirection, .leftToRight)
    .frame(maxWidth: .infinity)
  }
}

/// Lays the 12 cells of the keypad out in four rows of three, each a square of one size, centred
/// in the width it is given. A key is a fixed square, as Compose's `requiredSize`: a parent that
/// is too small gets a keypad that overflows it rather than ovals.
struct PinKeypadLayout: Layout {
  /// The metrics for the room `proposal` offers.
  static func metrics(for proposal: ProposedViewSize) -> PinKeypadMetrics {
    PinKeypadMetrics.fitting(
      maxWidth: proposal.width ?? .infinity, maxHeight: proposal.height ?? .infinity)
  }

  func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
    let size = Self.metrics(for: proposal).size
    return CGSize(width: proposal.width ?? size.width, height: size.height)
  }

  func placeSubviews(
    in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()
  ) {
    let metrics = Self.metrics(for: proposal)
    let left = bounds.midX - metrics.size.width / 2
    for (index, subview) in subviews.enumerated() {
      let row = index / PinKeypadMetrics.columns
      let column = index % PinKeypadMetrics.columns
      subview.place(
        at: CGPoint(
          x: left + CGFloat(column) * (metrics.keySize + metrics.gap),
          y: bounds.minY + CGFloat(row) * (metrics.keySize + metrics.gap)),
        anchor: .topLeading,
        proposal: ProposedViewSize(width: metrics.keySize, height: metrics.keySize))
    }
  }
}

struct PinKeyView: View {
  @Environment(\.nyxTheme) private var theme
  let key: PinKeyboardKey
  let action: () -> Void

  var body: some View {
    PinKeyShell(action: action) { label }
      .accessibilityIdentifier(key.accessibilityIdentifier)
  }

  @ViewBuilder
  private var label: some View {
    switch key {
    case .digit(let digit):
      // The digit is drawn in proportion to its key (28 sp on Figma's 72 dp key), not scaled again
      // by the text size setting: a key can shrink to the touch-target floor, and a digit at
      // 200% would be clipped by the round shape.
      GeometryReader { proxy in
        let style = ComponentTextStyles.pinKey
        let size = PinKeypadMetrics.digitSize(keySize: proxy.size.width)
        Text(String(digit))
          .font(NyxFont.font(for: style, size: size))
          .tracking(size * style.letterSpacing / style.fontSize)
          .foregroundStyle(theme.colors.content)
          .frame(width: proxy.size.width, height: proxy.size.height)
      }
    case .backspace:
      NyxIconView(
        icon: .backspace,
        size: NyxDimensions.iconSizeMedium,
        label: L10n.string(.contentDescPinBackspace)
      )
      .foregroundStyle(theme.colors.content)
    }
  }
}

#Preview("PinKeyboard") {
  PinKeyboard(onKeyPress: { _ in }, onBackspace: {})
    .padding(.vertical, NyxDimensions.pinScreenBottomPadding)
    .frame(maxHeight: .infinity)
    .background(NyxPalette.dark.background)
    .nyxTheme()
}

/// The biometric key, drawn as the backspace is.
struct PinBiometryKeyView: View {
  @Environment(\.nyxTheme) private var theme
  let key: PinBiometryKey

  var body: some View {
    PinKeyShell(action: key.action) {
      NyxIconView(icon: key.icon, size: NyxDimensions.iconSizeMedium, label: key.label)
        .foregroundStyle(theme.colors.content)
    }
    .accessibilityIdentifier(NyxTestTags.pinKeyBiometry)
  }
}

/// The round glass of a key around its label.
struct PinKeyShell<Label: View>: View {
  let action: () -> Void
  @ViewBuilder let label: Label

  var body: some View {
    Button(action: action) {
      label
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .glassFill(in: Circle())
    }
    // The clickable sits after `clip(CircleShape)`, so its ripple is a circle.
    .buttonStyle(NyxPressStyle(shape: AnyShape(Circle())))
  }
}
