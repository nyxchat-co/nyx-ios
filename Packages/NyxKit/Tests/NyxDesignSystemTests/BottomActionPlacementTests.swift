import SwiftUI
import Testing
import ViewInspector

@testable import NyxDesignSystem

@MainActor
struct BottomActionPlacementTests {
  @Test("a lone button is placed by bottomAction with no bar view around it")
  func loneButtonHasNoBar() throws {
    let view = Text("Next").bottomAction()

    #expect(throws: (any Error).self) { try view.inspect().find(BottomActionBar<Text>.self) }
    _ = try view.inspect().find(text: "Next")
  }
}
