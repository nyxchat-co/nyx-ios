import Foundation
import NyxL10n
import NyxProtocol

/// One emoji of the picker and its skin-tone variants, which are empty when it has none.
struct EmojiEntry: Hashable {
  let base: String
  let variants: [String]
}

struct EmojiGroup: Hashable {
  let title: L10nKey
  let entries: [EmojiEntry]
}

/// The emoji of the full picker, from Unicode's `emoji-test.txt` as `emoji.json` holds it: the
/// standard groups in order, each emoji with its variants for one skin tone. What this system
/// cannot draw yet, and what `EmojiRules` would refuse to send, is left out.
enum EmojiCatalog {
  static let groups: [EmojiGroup] = load()

  private struct File: Decodable {
    struct Group: Decodable {
      let name: String
      let emoji: [String]
    }

    let groups: [Group]
    let since: [String: Double]
  }

  private static let titles: [String: L10nKey] = [
    "Smileys & Emotion": .emojiGroupSmileys,
    "People & Body": .emojiGroupPeople,
    "Animals & Nature": .emojiGroupAnimals,
    "Food & Drink": .emojiGroupFood,
    "Travel & Places": .emojiGroupTravel,
    "Activities": .emojiGroupActivities,
    "Objects": .emojiGroupObjects,
    "Symbols": .emojiGroupSymbols,
    "Flags": .emojiGroupFlags,
  ]

  private static func load() -> [EmojiGroup] {
    guard let url = Bundle.module.url(forResource: "emoji", withExtension: "json"),
      let data = try? Data(contentsOf: url),
      let file = try? JSONDecoder().decode(File.self, from: data)
    else { return [] }
    let drawable = drawableVersion()
    return file.groups.compactMap { group in
      guard let title = titles[group.name] else { return nil }
      let entries = group.emoji.compactMap { packed -> EmojiEntry? in
        let parts = packed.split(separator: "|").map(String.init)
        guard let base = parts.first, EmojiRules.isValid(base),
          (file.since[base] ?? 0) <= drawable
        else { return nil }
        return EmojiEntry(base: base, variants: parts.dropFirst().filter(EmojiRules.isValid))
      }
      return entries.isEmpty ? nil : EmojiGroup(title: title, entries: entries)
    }
  }

  /// The newest Emoji version this iOS draws.
  private static func drawableVersion() -> Double {
    let os = ProcessInfo.processInfo.operatingSystemVersion
    let release = os.majorVersion * 100 + os.minorVersion
    if release >= 2604 { return 17.0 }
    if release >= 1804 { return 16.0 }
    if release >= 1704 { return 15.1 }
    return 15.0
  }
}
