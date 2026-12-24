import SwiftUI
import Testing

@testable import NyxDesignSystem

struct AvatarTileTests {
  @Test func hairlineIsHalfAPoint() {
    #expect(AvatarTile<EmptyView>.hairlineWidth == 0.5)
  }
}

struct ChatItemSelectionTests {
  @Test func selectedRowShowsOnlyTheCheckmarkOnItsTrailingSide() {
    #expect(ChatItem.trailingShowsCheckmarkOnly(isSelected: true))
  }

  @Test func unselectedRowKeepsItsTimeAndBadge() {
    #expect(!ChatItem.trailingShowsCheckmarkOnly(isSelected: false))
  }
}
