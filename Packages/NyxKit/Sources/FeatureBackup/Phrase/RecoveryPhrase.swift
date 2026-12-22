import CryptoKit
import Foundation
import NyxFoundation

/// Why a typed recovery phrase was refused; checked before the backup file is opened.
public enum PhraseProblem: Error, Sendable, Equatable {
  case wordCount

  /// The word at `position`, counted from 1, is not in the word list.
  case unknownWord(position: Int)

  case checksum
}

/// The 2048 words of the BIP-39 English list, in the file's order: a word's line number minus one
/// is its index. A recovery phrase is 12 of them, 128 random bits followed by the first 4 bits of
/// their SHA-256, cut into 11-bit indices, so a mistyped word is mostly caught before the slow key
/// derivation runs. About one wrong word in sixteen still passes the checksum.
///
/// The phrase is the backup's passphrase as it is: `RecoveryPhrase.canonical()` always rebuilds
/// the lowercase words joined by single spaces, and the Android and iOS apps feed those exact
/// bytes to the same Argon2id.
public struct RecoveryWordlist: Sendable {
  private static let size = 2048
  fileprivate static let entropyBytes = 16
  fileprivate static let wordCount = 12
  private static let wordBits = 11

  private let words: [String]

  public init(words: [String]) {
    precondition(words.count == Self.size, "The list has \(Self.size) words")
    self.words = words
  }

  /// The BIP-39 English list of `NyxFoundation`, shared with the one-time word codes.
  public static let bundled = RecoveryWordlist(words: Bip39Wordlist.english)

  /// A text file of the module's `Wordlist` resources: the licence the list ships with.
  static func resource(_ name: String) -> URL {
    guard
      let url = Bundle.module.url(forResource: name, withExtension: "txt", subdirectory: "Wordlist")
    else { preconditionFailure("\(name).txt is missing from the bundle") }
    return url
  }

  /// A new phrase from 16 fresh bytes of the system's secure generator.
  public func newPhrase() -> RecoveryPhrase {
    let entropy = SecretBytes(count: Self.entropyBytes) { buffer in
      var generator = SystemRandomNumberGenerator()
      for index in buffer.indices { buffer[index] = .random(in: .min ... .max, using: &generator) }
    }
    defer { entropy.wipe() }
    return phrase(entropy: entropy)
  }

  /// The phrase that encodes `entropy`, 16 bytes.
  public func phrase(entropy: SecretBytes) -> RecoveryPhrase {
    precondition(entropy.count == Self.entropyBytes, "A phrase takes \(Self.entropyBytes) bytes")
    let indices = SecretBytes(count: 2 * Self.wordCount) { buffer in
      entropy.withUnsafeBytes { entropy in
        let checksum = Self.checksumByte(of: entropy)
        for word in 0..<Self.wordCount {
          var index = 0
          for bit in word * Self.wordBits..<(word + 1) * Self.wordBits {
            // The 128 bits of entropy come first, then the top bits of the checksum byte
            let byte = bit < 8 * Self.entropyBytes ? entropy[bit / 8] : checksum
            index = index << 1 | Int((byte >> (7 - bit % 8)) & 1)
          }
          buffer.storeBytes(of: UInt16(index), toByteOffset: 2 * word, as: UInt16.self)
        }
      }
    }
    return RecoveryPhrase(indices: indices, list: words)
  }

  /// Reads `text` as a phrase: words split on any white space, upper case folded, so a paste or a
  /// keyboard's capital letter does no harm. Nothing of `text` is kept. The count is checked
  /// first, then each word, then the checksum.
  public func parse(_ text: String) -> Result<RecoveryPhrase, PhraseProblem> {
    let scalars = text.unicodeScalars
    var ranges: [Range<String.Index>] = []
    var at = scalars.startIndex
    while ranges.count <= Self.wordCount {
      while at < scalars.endIndex, isSeparator(scalars[at]) { at = scalars.index(after: at) }
      if at == scalars.endIndex { break }
      let start = at
      while at < scalars.endIndex, !isSeparator(scalars[at]) { at = scalars.index(after: at) }
      ranges.append(start..<at)
    }
    guard ranges.count == Self.wordCount else { return .failure(.wordCount) }

    var problem: PhraseProblem?
    let indices = SecretBytes(count: 2 * Self.wordCount) { buffer in
      for (word, range) in ranges.enumerated() {
        guard let index = indexOf(scalars[range]) else {
          problem = .unknownWord(position: word + 1)
          return
        }
        buffer.storeBytes(of: UInt16(index), toByteOffset: 2 * word, as: UInt16.self)
      }
      if !Self.checksumHolds(UnsafeRawBufferPointer(buffer)) { problem = .checksum }
    }
    if let problem { return .failure(problem) }
    return .success(RecoveryPhrase(indices: indices, list: words))
  }

  /// Up to `limit` words that start with `prefix`, in list order.
  public func startingWith(_ prefix: String, limit: Int) -> [String] {
    if prefix.isEmpty { return [] }
    let folded = prefix.unicodeScalars.map(fold)
    var low = 0
    var high = words.count
    while low < high {
      let mid = (low + high) / 2
      if words[mid].unicodeScalars.lexicographicallyPrecedes(folded) {
        low = mid + 1
      } else {
        high = mid
      }
    }
    let matches = words[low...].lazy.prefix(while: { $0.unicodeScalars.starts(with: folded) })
    return Array(matches.prefix(limit))
  }

  private static func checksumByte(of entropy: UnsafeRawBufferPointer) -> UInt8 {
    var hasher = SHA256()
    hasher.update(bufferPointer: entropy)
    return hasher.finalize().withUnsafeBytes { $0[0] }
  }

  /// Whether the 4 bits after the entropy in `indices` are the first 4 bits of its SHA-256.
  private static func checksumHolds(_ indices: UnsafeRawBufferPointer) -> Bool {
    func bit(_ position: Int) -> UInt8 {
      let word = indices.loadUnaligned(
        fromByteOffset: 2 * (position / wordBits), as: UInt16.self)
      return UInt8((word >> (wordBits - 1 - position % wordBits)) & 1)
    }
    let entropy = SecretBytes(count: entropyBytes) { buffer in
      for position in 0..<8 * entropyBytes {
        buffer[position / 8] |= bit(position) << (7 - position % 8)
      }
    }
    defer { entropy.wipe() }
    let checksum = entropy.withUnsafeBytes(checksumByte(of:))
    return (0..<4).allSatisfy { bit(8 * entropyBytes + $0) == (checksum >> (7 - $0)) & 1 }
  }

  /// Binary search of the folded `typed` in the sorted list.
  private func indexOf(_ typed: Substring.UnicodeScalarView) -> Int? {
    var low = 0
    var high = words.count - 1
    while low <= high {
      let mid = (low + high) / 2
      let order = compare(typed, words[mid])
      if order == 0 { return mid }
      if order < 0 { high = mid - 1 } else { low = mid + 1 }
    }
    return nil
  }
}

/// Twelve words of a `RecoveryWordlist`, held as indices in memory this type owns, so no `String`
/// carries the phrase until the user taps Copy. `wipe()` drops them; a wiped phrase has no words.
public final class RecoveryPhrase: CustomStringConvertible {
  private let indices: SecretBytes
  private let list: [String]
  private var isWiped = false

  fileprivate init(indices: SecretBytes, list: [String]) {
    self.indices = indices
    self.list = list
  }

  /// The words in order, entries of the word list.
  public var words: [String] {
    guard !isWiped else { return [] }
    return (0..<RecoveryWordlist.wordCount).map { word in
      let index = indices.withUnsafeBytes {
        $0.loadUnaligned(fromByteOffset: 2 * word, as: UInt16.self)
      }
      return list[Int(index)]
    }
  }

  /// The key-derivation input: the words joined by single spaces.
  public func canonical() -> String {
    words.joined(separator: " ")
  }

  /// Whether `typed`, ignoring case and surrounding white space, is the word at `position`,
  /// counted from 1.
  public func hasWord(at position: Int, typed: String) -> Bool {
    let held = words
    guard held.indices.contains(position - 1) else { return false }
    let scalars = typed.unicodeScalars
    guard
      let start = scalars.firstIndex(where: { !isSeparator($0) }),
      let end = scalars.lastIndex(where: { !isSeparator($0) })
    else { return false }
    return compare(scalars[start...end], held[position - 1]) == 0
  }

  public func wipe() {
    indices.wipe()
    isWiped = true
  }

  public var description: String {
    "RecoveryPhrase(\(isWiped ? 0 : RecoveryWordlist.wordCount) words)"
  }
}

/// What `java.lang.Character` calls white space or a space character, which is what nyx-android
/// splits a typed phrase on.
private func isSeparator(_ scalar: Unicode.Scalar) -> Bool {
  switch scalar.properties.generalCategory {
  case .spaceSeparator, .lineSeparator, .paragraphSeparator: true
  default: (0x09...0x0D).contains(scalar.value) || (0x1C...0x1F).contains(scalar.value)
  }
}

/// Lower case for A-Z only, with no locale in play: the list is plain ASCII.
private func fold(_ scalar: Unicode.Scalar) -> Unicode.Scalar {
  ("A"..."Z").contains(scalar) ? Unicode.Scalar(UInt8(scalar.value) + 32) : scalar
}

/// How the folded `typed` orders against `word`: negative, zero or positive.
private func compare(_ typed: some Sequence<Unicode.Scalar>, _ word: String) -> Int {
  var wordScalars = word.unicodeScalars.makeIterator()
  for scalar in typed {
    guard let next = wordScalars.next() else { return 1 }
    let order = Int(fold(scalar).value) - Int(next.value)
    if order != 0 { return order }
  }
  return wordScalars.next() == nil ? 0 : -1
}
