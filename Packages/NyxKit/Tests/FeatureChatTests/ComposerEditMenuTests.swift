import Testing
import UIKit

@testable import FeatureChat

@MainActor
struct ComposerEditMenuTests {
  @Test("the composer's edit menu keeps Cut, Copy and Paste and drops Look Up, Translate and Share")
  func trimsTheMenu() {
    let edit = UIMenu(identifier: .standardEdit, children: [UIAction(title: "Copy") { _ in }])
    let lookup = UIMenu(identifier: .lookup, children: [UIAction(title: "Look Up") { _ in }])
    let share = UIMenu(identifier: .share, children: [UIAction(title: "Share") { _ in }])
    let suggestion = UIAction(title: "Spelling") { _ in }

    let kept = ComposerTextView.trimmed([edit, lookup, share, suggestion]).children

    #expect(kept.count == 2)
    #expect(kept.contains(edit))
    #expect(kept.contains(suggestion))
  }
}
