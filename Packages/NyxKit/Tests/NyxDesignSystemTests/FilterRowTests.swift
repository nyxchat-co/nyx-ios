import NyxDomain
import NyxTestSupport
import SwiftUI
import Testing

@testable import NyxDesignSystem

/// What a filter chip does when its row offers it less room than its name takes: it stays one line
/// at the width of its name, selected or not, and the row scrolls.
@MainActor
struct FilterRowTests {
  /// Names of every length the languages give a filter, and one longer than any of them.
  private nonisolated static let names = [
    "All", "People", "Messages", "Personen", "Beziehungsweise Personen", "Mensajes y grupos",
    "Все сообщения и группы", "メッセージとグループ",
  ]

  private static let roomy = CGSize(width: 1000, height: 1000)

  private static func size(
    _ name: String, isSelected: Bool, proposedWidth: CGFloat? = nil
  ) -> CGSize {
    LayoutHost.fittingSize(
      of: FilterButton(name, isSelected: isSelected) {}.nyxTheme(),
      proposal: CGSize(width: proposedWidth ?? roomy.width, height: roomy.height))
  }

  @Test(
    "a chip keeps the width of its name on one line in a room too narrow for it",
    arguments: names, [true, false])
  func staysOneLine(name: String, isSelected: Bool) {
    let ideal = Self.size(name, isSelected: isSelected)
    let squeezed = Self.size(name, isSelected: isSelected, proposedWidth: ideal.width / 2)

    #expect(squeezed.width == ideal.width)
    #expect(squeezed.height == ideal.height)
    // One line: a chip is a line of text and its padding, never two lines tall
    #expect(ideal.height < 60)
  }

  @Test("a selected chip is no narrower than its text, so People is not cut")
  func selectedPeopleIsWholeWord() {
    let people = Self.size("People", isSelected: true)
    let squeezed = Self.size("People", isSelected: true, proposedWidth: 40)

    #expect(squeezed == people)
  }

  @Test("a row of chips offered less than their total width scrolls, each chip whole")
  func rowScrolls() {
    let chips = FilterRow(spacing: 12, horizontalPadding: 20) {
      ForEach(["People", "Messages", "Groups"], id: \.self) { name in
        FilterButton(name, isSelected: name == "People") {}
      }
    }
    .nyxTheme()

    let roomyHeight = LayoutHost.fittingSize(of: chips, proposal: Self.roomy).height
    let narrow = LayoutHost.fittingSize(of: chips, proposal: CGSize(width: 150, height: 1000))

    // The row takes the width it is offered and stays one chip tall instead of wrapping
    #expect(narrow.width == 150)
    #expect(narrow.height == roomyHeight)
  }
}
