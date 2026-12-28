import NyxTestSupport
import SwiftUI
import Testing

@testable import NyxAppCore

@MainActor
struct SecondCallerCardTests {
  private static let (green, red): (UInt32, UInt32) = (0x84D25D, 0xE22B1F)

  @Test(
    "Answer and Decline are whole circles in the order of the ring screen, whatever the text size",
    arguments: [DynamicTypeSize.large, .xxxLarge, .accessibility5],
    [LayoutDirection.leftToRight, .rightToLeft])
  func circles(textSize: DynamicTypeSize, direction: LayoutDirection) {
    let phone = CGSize(width: 375, height: 667)
    let card = SecondCallerCard(answer: {}, decline: {})
      .nyxTheme()
      .environment(\.dynamicTypeSize, textSize)
      .environment(\.layoutDirection, direction)
    let snapshot = ViewSnapshot(card.frame(width: phone.width), size: phone)

    func edges(of colour: UInt32) -> (first: Int, last: Int)? {
      let columns = (0..<Int(phone.width)).filter {
        snapshot.count(near: colour, in: CGRect(x: $0, y: 0, width: 1, height: 667)) > 0
      }
      return columns.first.flatMap { first in columns.last.map { (first, $0) } }
    }
    let (answer, decline) = (edges(of: Self.green), edges(of: Self.red))
    for circle in [answer, decline] {
      #expect((circle?.last ?? 0) - (circle?.first ?? 0) >= 50)
      #expect((circle?.first ?? 0) > 0 && (circle?.last ?? 375) < 374)
    }
    #expect(((answer?.last ?? 0) < (decline?.first ?? 0)) == (direction == .leftToRight))
  }
}
