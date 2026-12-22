import NyxTestSupport
import SwiftUI
import Testing

@testable import NyxDesignSystem

/// How far a settings row's supporting paragraph stands under its label.
@MainActor
struct SettingsRowTextTests {
  private static let proposal = CGSize(width: 300, height: 1000)
  private static let paragraph =
    "Locks the app after a while, and asks for the PIN again when it opens"

  private static func height<V: View>(_ view: V) -> CGFloat {
    LayoutHost.fittingSize(of: view.nyxTheme(), proposal: proposal).height
  }

  @Test("the paragraph stands the settings spacing under the label")
  func paragraphIsSpacedFromTheLabel() {
    let label = Self.height(SettingsRowText(label: "Auto-lock"))
    let paragraph = Self.height(
      Text(Self.paragraph).nyxTextStyleInLineBox(NyxTypography.bodySmall))
    let both = Self.height(SettingsRowText(label: "Auto-lock", supportingText: Self.paragraph))

    // Within a point: the line heights of a wrapped paragraph round on the pixel grid
    #expect(abs(both - (label + SettingsDefaults.supportingTextSpacing + paragraph)) < 1)
  }

  @Test("the settings spacing is a gap, larger than none, from the design system's spacings")
  func spacingToken() {
    #expect(SettingsDefaults.supportingTextSpacing > 0)
    #expect(SettingsDefaults.supportingTextSpacing == NyxDimensions.spacingXSmall)
  }
}
