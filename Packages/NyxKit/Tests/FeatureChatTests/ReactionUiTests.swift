import NyxDomain
import Testing

@testable import FeatureChat

/// The chips under a bubble and the lines of the reactors sheet: nyx-android's `ReactionUiTest`.
struct ReactionUiTests {
  private static let me = "did:peer:2.Ez6LSpSelf"

  private static func reaction(_ message: String, _ reactor: String, _ emoji: String, at: Int64)
    -> MessageReaction
  {
    MessageReaction(messageId: message, reactorDid: reactor, emoji: emoji, at: at)
  }

  @Test("a chip counts its reactors, is ours when we are one, and the most held comes first")
  func chipsCountAndOrder() {
    let strips = reactionStripsOf(
      [
        Self.reaction("m1", "a", "😂", at: 1),
        Self.reaction("m1", "b", "👍", at: 2),
        Self.reaction("m1", Self.me, "👍", at: 3),
        Self.reaction("m1", "c", "❤️", at: 4),
        Self.reaction("m2", "a", "🙏", at: 5),
      ], ownDid: Self.me)

    #expect(
      strips["m1"]
        == ReactionStripUi(chips: [
          ReactionChipUi(emoji: "👍", count: 2, own: true),
          ReactionChipUi(emoji: "😂", count: 1, own: false),
          ReactionChipUi(emoji: "❤️", count: 1, own: false),
        ]))
    #expect(strips["m1"]?.ownEmoji == "👍")
    #expect(strips["m2"]?.ownEmoji == nil)
    #expect(strips["m3"] == nil)
  }

  @Test("nothing is ours while our DID is unknown")
  func noOwnWithoutDid() {
    let strips = reactionStripsOf([Self.reaction("m1", Self.me, "👍", at: 1)], ownDid: nil)

    #expect(strips["m1"]?.ownEmoji == nil)
  }

  @Test("the reactors of a message run in the order they reacted")
  func reactorsRunInOrder() {
    let held = [
      Self.reaction("m1", "b", "👍", at: 9),
      Self.reaction("m2", "z", "👍", at: 1),
      Self.reaction("m1", "a", "😂", at: 4),
    ]

    #expect(reactorsOf(held, messageId: "m1").map(\.reactorDid) == ["a", "b"])
  }
}
