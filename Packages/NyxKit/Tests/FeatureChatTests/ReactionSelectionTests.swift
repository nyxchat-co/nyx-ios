import CoreGraphics
import Testing

@testable import FeatureChat

/// Which chips a row draws and how many emoji "+N" stands for: nyx-android's
/// `SelectReactionChipsTest`.
struct ReactionSelectionTests {
  private static func chip(_ emoji: String, _ count: Int = 1, own: Bool = false) -> ReactionChipUi {
    ReactionChipUi(emoji: emoji, count: count, own: own)
  }

  fileprivate struct Case: CustomTestStringConvertible {
    let name: String
    let chips: [ReactionChipUi]
    let available: CGFloat
    let shown: [String]
    let hidden: Int

    var testDescription: String { name }
  }

  private static let wide: CGFloat = 400

  fileprivate static let cases = [
    Case(name: "none", chips: [], available: wide, shown: [], hidden: 0),
    Case(
      name: "three fit and need no +N",
      chips: [chip("👍", 4), chip("❤️", 2), chip("😂")], available: wide,
      shown: ["👍", "❤️", "😂"], hidden: 0),
    Case(
      name: "the fourth and fifth emoji are counted, not drawn",
      chips: [chip("👍", 4), chip("❤️", 3), chip("😂", 2), chip("🙏"), chip("🔥")],
      available: wide, shown: ["👍", "❤️", "😂"], hidden: 2),
    Case(
      name: "ours outside the top three takes the third place and the order stays by count",
      chips: [chip("👍", 4), chip("❤️", 3), chip("😂", 2), chip("🙏", 1, own: true), chip("🔥")],
      available: wide, shown: ["👍", "❤️", "🙏"], hidden: 2),
    Case(
      name: "ours among the top three stays where it is",
      chips: [chip("👍", 4), chip("❤️", 3, own: true), chip("😂", 2), chip("🙏")],
      available: wide, shown: ["👍", "❤️", "😂"], hidden: 1),
    Case(
      name: "a narrow row moves trailing chips into +N",
      chips: [chip("👍", 4), chip("❤️", 3), chip("😂", 2)],
      available: ReactionChipWidth.chip(count: 4) + ReactionChipWidth.gap
        + ReactionChipWidth.overflow(hidden: 2),
      shown: ["👍"], hidden: 2),
    Case(
      name: "a narrow row keeps ours and drops the others",
      chips: [chip("👍", 4), chip("❤️", 3), chip("😂", 2, own: true)],
      available: ReactionChipWidth.chip(count: 2) + ReactionChipWidth.gap
        + ReactionChipWidth.overflow(hidden: 2),
      shown: ["😂"], hidden: 2),
    Case(
      name: "ours stays even when nothing fits",
      chips: [chip("👍", 4), chip("😂", 2, own: true)], available: 10,
      shown: ["😂"], hidden: 1),
  ]

  @Test(arguments: cases)
  fileprivate func selects(_ testCase: Case) {
    let selection = selectReactionChips(testCase.chips, available: testCase.available)

    #expect(selection.chips.map(\.emoji) == testCase.shown)
    #expect(selection.hidden == testCase.hidden)
  }

  @Test("ties keep the order of the chips given, which is the order they were first used")
  func tiesKeepTheGivenOrder() {
    let selection = selectReactionChips(
      [Self.chip("🙏"), Self.chip("🔥"), Self.chip("👍"), Self.chip("😂")], available: Self.wide)

    #expect(selection.chips.map(\.emoji) == ["🙏", "🔥", "👍"])
    #expect(selection.hidden == 1)
  }
}
