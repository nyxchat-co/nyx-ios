import NyxDesignSystem
import Testing
import ViewInspector

@testable import FeatureSettings

/// The rows of a pick-one list: the row speaks its own state, so the mark at its end says nothing.
@MainActor
struct ChoiceRowTests {
  @Test("the mark of a row is hidden from VoiceOver, selected or not", arguments: [true, false])
  func markIsSilent(isSelected: Bool) throws {
    let row = LockTimeoutItem(label: "1 minute", isSelected: isSelected, onClick: {})

    let mark = try row.inspect().find(SelectionMark.self)

    #expect(try mark.zStack().accessibilityHidden())
  }

  @Test("each option is its own button element named by its text, the chosen one selected")
  func optionsAreSeparateElements() throws {
    let sheet = ChoiceSheet(
      title: "Media quality",
      choices: [Choice(value: 1, label: "Standard"), Choice(value: 2, label: "HD")],
      selected: 2, onSelect: { _ in }, onDismiss: {})

    let tree = try sheet.inspect()
    let standard = try tree.find(button: "Standard")
    let hd = try tree.find(button: "HD")

    #expect(try standard.accessibilityLabel().string() == "Standard")
    #expect(try hd.accessibilityLabel().string() == "HD")
    #expect(LockTimeoutItem.accessibilityTraits(isSelected: false) == [.isButton])
    #expect(LockTimeoutItem.accessibilityTraits(isSelected: true) == [.isButton, .isSelected])
  }
}
