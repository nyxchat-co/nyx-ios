import CoreGraphics
import NyxDomain

/// One chip of the strip under a bubble: an emoji, how many people hold it, and whether one of
/// them is us, which highlights it and makes a tap take it back.
struct ReactionChipUi: Sendable, Hashable {
  let emoji: String
  let count: Int
  let own: Bool
}

/// The reactions under one bubble, most held first. A person holds at most one reaction to a
/// message, so `ownEmoji` is the one we hold, if any.
struct ReactionStripUi: Sendable, Hashable {
  let chips: [ReactionChipUi]

  var ownEmoji: String? { chips.first { $0.own }?.emoji }
}

/// The chips a row shows and how many distinct emoji its "+N" chip stands for.
struct ReactionSelection: Equatable {
  let chips: [ReactionChipUi]
  let hidden: Int
}

/// How wide a chip draws, in points, for the row to know before it lays out: the glyph, the
/// number once more than one person holds it, and the padding. Rough on purpose; it only decides
/// when the row has to give up a chip.
enum ReactionChipWidth {
  static let gap: CGFloat = .ui(4)
  private static let padding: CGFloat = .ui(12)
  private static let glyph: CGFloat = .ui(15)
  private static let digit: CGFloat = .ui(7)

  static func chip(count: Int) -> CGFloat {
    padding + glyph + (count > 1 ? gap + digit * CGFloat(String(count).count) : 0)
  }

  static func overflow(hidden: Int) -> CGFloat {
    padding + digit * CGFloat(1 + String(hidden).count)
  }
}

let maxReactionChips = 3

/// The chips to draw out of `chips`, most held first, in a row `available` points wide: at most
/// three, our own always among them (it takes the third place when the top three lack it), still
/// in the order of `chips`. The emoji left out are counted in `hidden`, which a "+N" chip shows.
/// When even those do not fit, trailing chips other than ours move into the count, so the row
/// never reaches past `available`.
func selectReactionChips(_ chips: [ReactionChipUi], available: CGFloat) -> ReactionSelection {
  var kept = Array(chips.indices.prefix(maxReactionChips))
  if let own = chips.firstIndex(where: \.own), !kept.contains(own) {
    kept[maxReactionChips - 1] = own
    kept.sort()
  }

  func width(of kept: [Int]) -> CGFloat {
    let hidden = chips.count - kept.count
    let widths =
      kept.map { ReactionChipWidth.chip(count: chips[$0].count) }
      + (hidden > 0 ? [ReactionChipWidth.overflow(hidden: hidden)] : [])
    return widths.reduce(0, +) + ReactionChipWidth.gap * CGFloat(max(widths.count - 1, 0))
  }

  while width(of: kept) > available, let drop = kept.lastIndex(where: { !chips[$0].own }) {
    kept.remove(at: drop)
  }
  return ReactionSelection(chips: kept.map { chips[$0] }, hidden: chips.count - kept.count)
}

/// The strip of every message in `reactions`, by message id. A chip counts the reactors of its
/// emoji and is `own` when `ownDid` is one of them; the chips run from the most held emoji to the
/// least, and among equals in the order they were first used. A message without a reaction has no
/// entry.
func reactionStripsOf(_ reactions: [MessageReaction], ownDid: String?) -> [String: ReactionStripUi]
{
  Dictionary(grouping: reactions, by: \.messageId).mapValues { held in
    var order: [CodeUnitKey] = []
    var reactorsOfEmoji: [CodeUnitKey: [MessageReaction]] = [:]
    for reaction in held {
      let key = CodeUnitKey(reaction.emoji)
      if reactorsOfEmoji[key] == nil { order.append(key) }
      reactorsOfEmoji[key, default: []].append(reaction)
    }
    let chips = order.enumerated().map { index, key in
      let reactors = reactorsOfEmoji[key] ?? []
      let own = ownDid.map { did in reactors.contains { KotlinText.equals($0.reactorDid, did) } }
      return (
        chip: ReactionChipUi(emoji: key.text, count: reactors.count, own: own ?? false),
        firstAt: reactors.map(\.at).min() ?? 0, index: index
      )
    }
    .sorted { ($1.chip.count, $0.firstAt, $0.index) < ($0.chip.count, $1.firstAt, $1.index) }
    return ReactionStripUi(chips: chips.map(\.chip))
  }
}

/// The reactions on `messageId`, in the order they were made: who holds which emoji, for the sheet
/// that names them.
func reactorsOf(_ reactions: [MessageReaction], messageId: String) -> [MessageReaction] {
  reactions.filter { KotlinText.equals($0.messageId, messageId) }.sorted { $0.at < $1.at }
}
