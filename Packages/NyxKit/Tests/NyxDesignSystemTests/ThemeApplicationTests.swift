import NyxDomain
import NyxTestSupport
import SwiftUI
import Testing

@testable import NyxDesignSystem

/// `nyxTheme(_:)` turns a mode into the palette the views below read, nyx-android's
/// `ThemeApplicationTest`: Dark and Light ignore the phone, System follows it.
@MainActor
struct ThemeApplicationTests {
  /// What a view under `nyxTheme(mode)` reads from its environment, with the phone `phone`.
  private func seen(_ mode: ThemeMode, phone: ColorScheme) -> (NyxTheme, NyxColor) {
    let probe = ThemeProbe()
    let renderer = ImageRenderer(
      content: probe.nyxTheme(mode).environment(\.colorScheme, phone))
    _ = renderer.cgImage
    return (probe.seenTheme.value, probe.seenContentColor.value)
  }

  @Test("a view shown with no theme reads the dark palette")
  func noTheme() {
    #expect(EnvironmentValues().nyxTheme == .dark)
    #expect(EnvironmentValues().nyxContentColor == NyxTheme.dark.colorScheme.onBackground)
  }

  @Test(
    "dark and light ignore the phone, system follows it, and the content colour goes with it",
    arguments: [
      (ThemeMode.dark, ColorScheme.light, NyxTheme.dark), (.dark, .dark, .dark),
      (.light, .light, .light), (.light, .dark, .light),
      (.system, .light, .light), (.system, .dark, .dark),
    ])
  func palette(mode: ThemeMode, phone: ColorScheme, expected: NyxTheme) {
    let (theme, contentColor) = seen(mode, phone: phone)

    #expect(theme == expected)
    #expect(contentColor == expected.colorScheme.onBackground)
  }

  @Test(
    "system follows the phone in a window that a mode had set to the other appearance",
    arguments: [
      (UIUserInterfaceStyle.light, ThemeMode.dark, NyxTheme.light),
      (.dark, .light, .dark),
    ])
  func systemAfterAFixedMode(phone: UIUserInterfaceStyle, from: ThemeMode, expected: NyxTheme) {
    // Given a window on a phone, drawn in a fixed mode of the other appearance
    let switcher = ModeSwitcher(mode: from)
    let seen = Seen<NyxTheme>(.dark)
    let host = WindowHost(ModeView(switcher: switcher, seen: seen), phone: phone)
    host.show()

    // When the person chooses System
    switcher.mode = .system
    host.settle()

    // Then the theme is the phone's
    #expect(seen.value == expected)
  }

  @Test("the window takes the mode's appearance, and system leaves it to the phone")
  func windowAppearance() {
    #expect(ThemeMode.dark.preferredColorScheme == .dark)
    #expect(ThemeMode.light.preferredColorScheme == .light)
    #expect(ThemeMode.system.preferredColorScheme == nil)
  }
}

@Observable
private final class ModeSwitcher {
  var mode: ThemeMode

  init(mode: ThemeMode) {
    self.mode = mode
  }
}

/// A view under the mode of a `ModeSwitcher` that writes down the theme it reads.
private struct ModeView: View {
  let switcher: ModeSwitcher
  let seen: Seen<NyxTheme>

  var body: some View {
    ThemeReader(seen: seen).nyxTheme(switcher.mode)
  }
}

private struct ThemeReader: View {
  let seen: Seen<NyxTheme>

  @Environment(\.nyxTheme) private var theme

  var body: some View {
    seen.value = theme
    return Color.clear.frame(width: 1, height: 1)
  }
}

/// A view that writes down the theme of its environment each time it is drawn.
private struct ThemeProbe: View {
  let seenTheme = Seen<NyxTheme>(.dark)
  let seenContentColor = Seen<NyxColor>(NyxColor(argb: 0))

  @Environment(\.nyxTheme) private var theme
  @Environment(\.nyxContentColor) private var contentColor

  var body: some View {
    seenTheme.value = theme
    seenContentColor.value = contentColor
    return Color.clear.frame(width: 1, height: 1)
  }
}

private final class Seen<Value>: @unchecked Sendable {
  var value: Value

  init(_ value: Value) {
    self.value = value
  }
}
