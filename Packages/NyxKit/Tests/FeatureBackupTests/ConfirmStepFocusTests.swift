import SwiftUI
import Testing

@testable import FeatureBackup

@Suite
struct ConfirmStepFocusTests {
  @Test(arguments: [(0, 1), (1, 2)])
  func submittingAWordFieldMovesFocusToTheNextOne(index: Int, next: Int) {
    #expect(ConfirmStep.nextFocus(after: index, of: 3) == next)
    #expect(label(ConfirmStep.submitLabel(at: index, of: 3)) == label(.next))
  }

  @Test
  func theLastWordFieldEndsTheEntry() {
    #expect(ConfirmStep.nextFocus(after: 2, of: 3) == nil)
    #expect(label(ConfirmStep.submitLabel(at: 2, of: 3)) == label(.done))
  }

  /// `SubmitLabel` is not `Equatable`, so the labels compare by what they print.
  private func label(_ label: SubmitLabel) -> String { String(describing: label) }
}

@MainActor
@Suite
struct ConfirmStepWordsTests {
  @Test
  func typedWordsComeInFieldOrderWithUntouchedFieldsEmpty() {
    #expect(ConfirmStep.words([2: "c", 0: "a"], count: 3) == ["a", "", "c"])
  }
}
