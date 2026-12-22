import CryptoKit
import Foundation
import NyxFoundation

/// The result of reading typed or pasted text as a one-time code.
public enum WordCodeParse: Sendable, Equatable {
  /// The 10 bytes of the code.
  case valid(Data)

  /// The word at `position`, counted from 1, is not in the list and is not one edit from a word.
  case unknownWord(position: Int)

  /// The words or letters read, but their check byte does not hold.
  case checksum

  /// Neither eight words nor 18 letters.
  case length
}

/// The shown forms of a one-time code `c` (80 bits) and the reading of text back into it
/// (`docs/protocols/word-codes.md`): nyx-android's `WordCode`. The 88 bits `c || chk` with
/// `chk = SHA-256("nyx-code/1 check" || c)[0]` are eight 11-bit indices into the BIP-39 English
/// list, or 18 Crockford base32 characters.
///
/// Reading is for text a person typed or pasted: case, spacing, numbering and punctuation do not
/// matter, a word may be cut to its first four letters or be one edit off, and eight words inside
/// a longer text are found. A bad check is told here, before any network or Argon2 work.
public struct WordCode: Sendable {
  private static let codeBytes = 10
  private static let wordCount = 8
  private static let wordBits = 11
  private static let letterCount = 18
  private static let checkedBits = 88
  private static let prefix = 4
  private static let crockford = Array("0123456789ABCDEFGHJKMNPQRSTVWXYZ")
  private static let checkLabel = Array("nyx-code/1 check".utf8)

  private let words: [String]
  private let indexOf: [String: Int]
  private let byPrefix: [String: [Int]]

  public init(words: [String]) {
    precondition(words.count == 2048, "The list has 2048 words")
    self.words = words
    indexOf = Dictionary(uniqueKeysWithValues: words.enumerated().map { ($1, $0) })
    byPrefix = Dictionary(grouping: words.indices, by: { String(words[$0].prefix(Self.prefix)) })
  }

  /// The eight words of `code`.
  public func words(of code: Data) -> [String] {
    let bits = Self.bits(of: code)
    return (0..<Self.wordCount).map {
      words[Self.readBits(bits, $0 * Self.wordBits, Self.wordBits)]
    }
  }

  /// The 18 letters of `code`, as `XXXXXX-XXXXXX-XXXXXX`.
  public func letters(of code: Data) -> String {
    let bits = Self.bits(of: code)
    let letters = (0..<Self.letterCount).map { Self.crockford[Self.readBits(bits, $0 * 5, 5)] }
    return stride(from: 0, to: letters.count, by: 6)
      .map { String(letters[$0..<min($0 + 6, letters.count)]) }.joined(separator: "-")
  }

  /// Reads at most `AppConstants.Invite.maxCodeInput` scalars of `text`: a paste of any size costs
  /// no more than that.
  public func parse(_ text: String) -> WordCodeParse {
    let text = String(
      String.UnicodeScalarView(text.unicodeScalars.prefix(AppConstants.Invite.maxCodeInput)))
    let tokens = Self.tokens(of: text)
    let fromWords = tokens.count >= Self.wordCount ? readWords(tokens) : nil
    if let words = fromWords, case .valid = words { return words }
    let fromLetters = readLetters(text)
    if case .valid = fromLetters { return fromLetters }
    return fromWords ?? fromLetters
  }

  private static func tokens(of text: String) -> [String] {
    var tokens: [String] = []
    var current = ""
    for scalar in text.lowercased().unicodeScalars {
      if scalar.value >= 97 && scalar.value <= 122 {
        current.unicodeScalars.append(scalar)
      } else if !current.isEmpty {
        tokens.append(current)
        current = ""
      }
    }
    if !current.isEmpty { tokens.append(current) }
    return tokens
  }

  private func readWords(_ tokens: [String]) -> WordCodeParse {
    let resolved = tokens.map(resolve)
    if tokens.count == Self.wordCount {
      if let missing = resolved.firstIndex(where: { $0 == nil }) {
        return .unknownWord(position: missing + 1)
      }
      return codeOf(resolved.compactMap { $0 }).map(WordCodeParse.valid) ?? .checksum
    }
    var windows = 0
    var found: [Data] = []
    for start in 0...(tokens.count - Self.wordCount) {
      let window = resolved[start..<start + Self.wordCount]
      if window.contains(where: { $0 == nil }) { continue }
      windows += 1
      if let code = codeOf(window.compactMap { $0 }) { found.append(code) }
    }
    defer { for index in found.indices.dropFirst() { found[index].wipeBytes() } }
    if let first = found.first, found.allSatisfy({ $0 == first }) { return .valid(first) }
    return windows > 0 ? .checksum : .length
  }

  /// The list index of `token`: the word itself, else the one word that starts with its first four
  /// letters, else the one word an edit away.
  private func resolve(_ token: String) -> Int? {
    if let index = indexOf[token] { return index }
    if token.count >= Self.prefix, let same = byPrefix[String(token.prefix(Self.prefix))],
      same.count == 1
    {
      return same[0]
    }
    let near = words.indices.filter { Self.withinOneEdit(token, words[$0]) }
    return near.count == 1 ? near[0] : nil
  }

  private func codeOf(_ indices: [Int]) -> Data? {
    var bits = [UInt8](repeating: 0, count: Self.wordCount * Self.wordBits / 8)
    for (word, index) in indices.enumerated() {
      for bit in 0..<Self.wordBits where (index >> (Self.wordBits - 1 - bit)) & 1 == 1 {
        Self.setBit(&bits, word * Self.wordBits + bit)
      }
    }
    return Self.codeIfChecked(bits)
  }

  private func readLetters(_ text: String) -> WordCodeParse {
    let flat: [Character] = text.uppercased().filter { $0.isASCII && ($0.isLetter || $0.isNumber) }
      .map {
        switch $0 {
        case "O": "0"
        case "I", "L": "1"
        default: $0
        }
      }
    guard flat.count == Self.letterCount else { return .length }
    let values = flat.compactMap { Self.crockford.firstIndex(of: $0) }
    guard values.count == flat.count else { return .length }
    var bits = [UInt8](repeating: 0, count: Self.letterCount * 5 / 8 + 1)
    for (letter, value) in values.enumerated() {
      for bit in 0..<5 where (value >> (4 - bit)) & 1 == 1 { Self.setBit(&bits, letter * 5 + bit) }
    }
    // The two bits after the 88 are padding and must be zero
    if Self.readBits(bits, Self.checkedBits, 2) != 0 { return .checksum }
    return Self.codeIfChecked(Array(bits[0..<Self.checkedBits / 8])).map(WordCodeParse.valid)
      ?? .checksum
  }

  private static func codeIfChecked(_ bits: [UInt8]) -> Data? {
    let code = Data(bits[0..<codeBytes])
    return bits[codeBytes] == checkByte(code) ? code : nil
  }

  private static func bits(of code: Data) -> [UInt8] {
    precondition(code.count == codeBytes, "A code is \(codeBytes) bytes")
    return Array(code) + [checkByte(code), 0]
  }

  private static func checkByte(_ code: Data) -> UInt8 {
    Array(SHA256.hash(data: Data(checkLabel) + code))[0]
  }

  private static func readBits(_ bits: [UInt8], _ from: Int, _ count: Int) -> Int {
    var value = 0
    for bit in from..<from + count {
      value = value << 1 | Int((bits[bit / 8] >> (7 - UInt8(bit % 8))) & 1)
    }
    return value
  }

  private static func setBit(_ bits: inout [UInt8], _ at: Int) {
    bits[at / 8] |= 0x80 >> UInt8(at % 8)
  }

  /// Whether `a` and `b` differ by one substitution, insertion, deletion or swap of neighbours.
  private static func withinOneEdit(_ a: String, _ b: String) -> Bool {
    let a = Array(a)
    let b = Array(b)
    if a == b || abs(a.count - b.count) > 1 { return false }
    if a.count == b.count {
      let diff = a.indices.filter { a[$0] != b[$0] }
      return diff.count == 1
        || (diff.count == 2 && diff[1] == diff[0] + 1 && a[diff[0]] == b[diff[1]]
          && a[diff[1]] == b[diff[0]])
    }
    let (short, long) = a.count < b.count ? (a, b) : (b, a)
    return long.indices.contains { skipped in
      var rest = long
      rest.remove(at: skipped)
      return rest == short
    }
  }
}
