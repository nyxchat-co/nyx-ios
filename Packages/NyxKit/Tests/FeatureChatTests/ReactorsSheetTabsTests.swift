import Testing

@testable import FeatureChat

/// The tabs of the sheet that names who reacted: nyx-android's `ReactorsSheetTabsTest`.
struct ReactorsSheetTabsTests {
  private static let lines = [
    ReactorLine(name: "Ana", emoji: "😂"),
    ReactorLine(name: "Bo", emoji: "👍"),
    ReactorLine(name: "You", emoji: "👍", own: true),
    ReactorLine(name: "Cy", emoji: "❤️"),
  ]

  @Test("All comes first with every reactor, then an emoji each, most held first")
  func tabsRunFromAllToEachEmoji() {
    let tabs = reactorTabs(of: Self.lines)

    #expect(
      tabs == [
        ReactorTab(emoji: nil, count: 4),
        ReactorTab(emoji: "👍", count: 2),
        ReactorTab(emoji: "😂", count: 1),
        ReactorTab(emoji: "❤️", count: 1),
      ])
  }

  @Test("a tab lists its emoji's reactors in the order they reacted, All lists everyone")
  func tabsListTheirReactors() {
    let tabs = reactorTabs(of: Self.lines)

    #expect(reactorLines(Self.lines, in: tabs[0]).map(\.name) == ["Ana", "Bo", "You", "Cy"])
    #expect(reactorLines(Self.lines, in: tabs[1]).map(\.name) == ["Bo", "You"])
    #expect(reactorLines(Self.lines, in: tabs[1]).filter(\.own).map(\.name) == ["You"])
  }

  @Test("no reactors leave only the All tab")
  func emptySheet() {
    #expect(reactorTabs(of: []) == [ReactorTab(emoji: nil, count: 0)])
  }
}
