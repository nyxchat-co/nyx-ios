import NyxTestSupport
import SwiftUI
import Testing

@testable import NyxDesignSystem

@MainActor
struct SelectionMarkTests {
  @Test(
    "the mark takes the same room selected or not, so no row changes size when the choice moves")
  func sameRoom() {
    let sizes = [true, false].map {
      LayoutHost.fittingSize(
        of: SelectionMark(selected: $0).nyxTheme(), proposal: CGSize(width: 100, height: 100))
    }

    // 24 points times the UI scale, rounded to the pixel grid
    #expect(abs(sizes[0].width - .ui(24)) < 0.5 && abs(sizes[0].height - .ui(24)) < 0.5)
    #expect(sizes[1] == sizes[0])
  }
}
