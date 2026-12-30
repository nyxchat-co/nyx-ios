import NyxDomain
import NyxTestSupport
import SwiftUI
import Testing

@testable import FeatureWhistles

@MainActor
struct WhistlesTabHeaderTests {
  @Test("the title over the whistles is large at their top and small once they are scrolled")
  func shrinksOnScroll() {
    let large = TabScreenHost(
      WhistlesContent(
        state: WhistlesUiState(), bottomContentPadding: 80, actions: WhistlesActions())
    ).titleInkHeight
    let list = (0..<30).map { index in
      Conversation(
        id: "w\(index)", name: "Organisation \(index)", participants: [], lastMessage: nil,
        unreadCount: 0, isPinned: false, createdAt: 0, updatedAt: 0, type: .whistle,
        status: .active, avatarUrl: nil)
    }
    let whistles = TabScreenHost(
      WhistlesContent(
        state: WhistlesUiState(filteredWhistles: list), bottomContentPadding: 80,
        actions: WhistlesActions()))
    let atTop = whistles.titleInkHeight
    whistles.scroll(to: 300)

    #expect(atTop == large)
    #expect(whistles.titleInkHeight < large - 5)
  }
}
