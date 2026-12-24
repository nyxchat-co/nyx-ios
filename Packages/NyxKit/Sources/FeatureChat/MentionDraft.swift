import NyxDomain
import NyxFoundation
import NyxProtocol

/// The mentions of the text in the composer: where the `@` a member is picked at stands, how a
/// mention follows the text as it is edited, and which members the list offers.
///
/// Offsets are UTF-16 code units of the field's text, as `MentionsCodec` counts them.
enum MentionDraft {
  /// The most members the list offers at once.
  static let maxSuggestions = 5

  private static let at: UInt16 = 0x40

  /// The `@` that starts the query at the end of `text`, and the query: an `@` at the start or
  /// after a character that is no letter or digit, with no blank in what follows it. Nil when the
  /// text does not end in one, and when that `@` already starts one of `mentions`.
  static func trigger(in text: String, mentions: [Mention] = []) -> (start: Int, query: String)? {
    let units = Array(text.utf16)
    guard let start = units.lastIndex(of: at) else { return nil }
    if start > 0, isLetterOrDigit(units[start - 1]) { return nil }
    if mentions.contains(where: { $0.start == start }) { return nil }
    let query = String(decoding: units[(start + 1)...], as: UTF16.self)
    if query.contains(where: \.isWhitespace) { return nil }
    if query.unicodeScalars.count > MentionsCodec.maxLen { return nil }
    return (start, query)
  }

  /// The members whose name or nickname starts, or has a word that starts, with `query`, in the
  /// list's order, without ourselves and without a member who has no name to write.
  static func suggestions(_ members: [GroupMember], ownDid: String?, query: String)
    -> [GroupMember]
  {
    let named = members.filter { member in
      !KotlinText.isBlank(member.name)
        && ownDid.map { !KotlinText.equals(member.groupDid, $0) } ?? true
    }
    let matching =
      query.isEmpty
      ? named
      : named.filter { member in
        starts(member.name, with: query) || member.nickname.map { starts($0, with: query) } == true
      }
    return Array(matching.prefix(maxSuggestions))
  }

  private static func starts(_ name: String, with query: String) -> Bool {
    let options: String.CompareOptions = [.anchored, .caseInsensitive, .diacriticInsensitive]
    return name.range(of: query, options: options) != nil
      || name.split(whereSeparator: \.isWhitespace).contains {
        $0.range(of: query, options: options) != nil
      }
  }

  /// `text` with the query that starts at `start` replaced by the `@name` of `member`, the name the
  /// group knows and never the nickname, and a space, and `mentions` with the new one at its end:
  /// the query is always the end of the text.
  static func picking(
    _ member: GroupMember, startingAt start: Int, in text: String, mentions: [Mention]
  ) -> (text: String, mentions: [Mention]) {
    let head = String(decoding: Array(text.utf16)[..<start], as: UTF16.self)
    let token = "@" + member.name
    let mention = Mention(start: start, len: token.utf16.count, did: member.groupDid)
    return (head + token + " ", mentions + [mention])
  }

  /// `mentions`, which stood in `old`, after the text became `new`. A mention that the edit
  /// touches, or that a letter or digit now sticks to, is gone; the others keep their words, and
  /// move with them.
  static func following(_ mentions: [Mention], from old: String, to new: String) -> [Mention] {
    if mentions.isEmpty { return [] }
    let before = Array(old.utf16)
    let after = Array(new.utf16)
    var head = 0
    while head < min(before.count, after.count), before[head] == after[head] { head += 1 }
    var tail = 0
    while tail < min(before.count, after.count) - head,
      before[before.count - 1 - tail] == after[after.count - 1 - tail]
    { tail += 1 }
    let editEnd = before.count - tail
    let delta = after.count - before.count
    let inserted = after[head..<(after.count - tail)]
    return mentions.compactMap { mention in
      let end = mention.start + mention.len
      if end < head || (end == head && !(inserted.first.map(isLetterOrDigit) ?? false)) {
        return mention
      }
      if mention.start >= editEnd {
        return Mention(start: mention.start + delta, len: mention.len, did: mention.did)
      }
      return nil
    }
  }

  /// The mentions to send with the trimmed `text`, when `field` was what the composer held: those
  /// that still hold, moved past the whitespace that was cut from the front, or none.
  static func forSending(_ mentions: [Mention], field: String, trimmed text: String) -> [Mention] {
    if mentions.isEmpty { return [] }
    let cut = String(field.unicodeScalars.prefix { KotlinText.isBlank(String($0)) }).utf16.count
    let moved = mentions.map { Mention(start: $0.start - cut, len: $0.len, did: $0.did) }
    return MentionsCodec.validated(moved, text: text)
  }

  private static func isLetterOrDigit(_ unit: UInt16) -> Bool {
    guard let scalar = Unicode.Scalar(unit) else { return false }
    return scalar.properties.isAlphabetic || scalar.properties.numericType != nil
  }
}
