import SwiftUI
import Testing

@testable import NyxDesignSystem

struct AvatarRingTests {
  @Test(arguments: [
    NyxDimensions.avatarSizeListItem, NyxDimensions.avatarSizeChatHeader,
  ])
  func contentSitsInsideTheRingWithoutChangingTheTileSize(size: CGFloat) {
    #expect(AvatarRing<EmptyView>.innerSide(size: size) == size - 2 * AvatarRing<EmptyView>.inset)
  }

  @Test func listTilesSitOnTheRowBackground() {
    #expect(AvatarRing<EmptyView>.listBackgroundAlpha == 0.92)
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
