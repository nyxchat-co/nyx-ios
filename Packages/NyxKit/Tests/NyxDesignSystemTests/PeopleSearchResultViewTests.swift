import NyxDomain
import NyxTestSupport
import SwiftUI
import Testing

@testable import NyxDesignSystem

/// What a person the search found paints: the avatar, and beside it the name with the match marked by `SearchHighlight`.
@MainActor
struct PeopleSearchResultViewTests {
  private static let size = CGSize(width: 375, height: 64)
  private static let background: UInt32 = 0x000000

  private static func snapshot(name: String, query: String) -> ViewSnapshot {
    ViewSnapshot(
      PeopleSearchResult(
        contact: RecentContact(
          userId: "u1", conversationId: "chat-u1", displayName: name, avatarUrl: nil,
          lastContactedAt: 0),
        searchQuery: query
      ) { _ in }
      .padding(.horizontal, 20)
      .nyxTheme(),
      size: size)
  }

  /// The strip to the right of the avatar (20 + 48 + 16 points in), where the name stands.
  private static let nameRegion = CGRect(x: 90, y: 0, width: 275, height: 64)

  @Test("the name is painted beside the avatar")
  func nameIsPainted() {
    let snapshot = Self.snapshot(name: "Marko Petrović", query: "")

    // The harness sees the avatar, 48 points from 20 in
    #expect(snapshot.isDrawn)
    let avatar = CGRect(x: 20, y: 0, width: 48, height: 64)
    #expect(snapshot.countNot(near: Self.background, in: avatar) > 500)

    #expect(snapshot.countNot(near: Self.background, in: Self.nameRegion) > 100)
  }

  @Test("the matched part sits on a faint wash of the content colour and the rest has none")
  func matchIsHighlighted() {
    let snapshot = Self.snapshot(name: "Marko Petrović", query: "Pet")

    // White at 14 % over the black background is 0x242424
    #expect(snapshot.count(near: 0x242424, tolerance: 6, in: Self.nameRegion) > 10)
    #expect(snapshot.count(near: 0xFFFFFF, in: Self.nameRegion) > 10)
    // Not the violet Android writes inline
    #expect(snapshot.count(near: 0x9D8CF2, tolerance: 24, in: Self.nameRegion) == 0)
  }
}

/// What a person of the recent contacts paints: the avatar, and under it the name on one line.
@MainActor
struct RecentContactAvatarViewTests {
  private static let size = CGSize(width: 200, height: 100)
  private static let background: UInt32 = 0x000000

  private static func snapshot(name: String) -> ViewSnapshot {
    ViewSnapshot(
      RecentContactAvatar(
        contact: RecentContact(
          userId: "u1", conversationId: "chat-u1", displayName: name, avatarUrl: nil,
          lastContactedAt: 0),
        onTap: {}, onLongPress: nil
      )
      .frame(width: size.width, alignment: .center)
      .nyxTheme(),
      size: size)
  }

  /// The strip under the avatar, 52 points times the UI scale, which is its height from the top.
  private static let nameRegion = CGRect(x: 0, y: 60, width: 200, height: 40)

  @Test("the name is painted under the avatar")
  func nameIsPainted() {
    let snapshot = Self.snapshot(name: "Marko")

    #expect(snapshot.isDrawn)
    #expect(snapshot.countNot(near: Self.background, in: Self.nameRegion) > 50)
  }

  @Test("a name longer than the item is cut inside the item's width, on one line")
  func longNameIsCut() {
    let snapshot = Self.snapshot(name: "Alexandra Konstantinopoulou-Wellington")
    let item = RecentContactsSection.itemWidth
    // The item's edges, out to whole points, so the regions count whole pixels
    let left = ((Self.size.width - item) / 2).rounded(.down)
    let right = ((Self.size.width + item) / 2).rounded(.up)
    // A point either side of the item's edges and of the image's is left to antialiasing
    let outside = [
      CGRect(x: 1, y: 60, width: left - 2, height: 40),
      CGRect(x: right + 1, y: 60, width: Self.size.width - right - 2, height: 40),
    ]

    #expect(snapshot.countNot(near: Self.background, in: Self.nameRegion) > 50)
    for region in outside {
      #expect(snapshot.countNot(near: Self.background, in: region) == 0)
    }
  }
}
