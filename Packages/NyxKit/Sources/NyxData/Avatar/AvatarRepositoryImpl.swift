import CoreGraphics
import CoreText
import Foundation
import NyxDomain
import NyxProtocol
import os

/// `AvatarRepository`: the port of nyx-android's `data/avatar/repository/AvatarRepositoryImpl.kt`,
/// which draws a letter avatar for a seed and keeps the last 50 in memory.
///
/// An avatar is `size` by `size` pixels, 8-bit RGBA in sRGB (Android's `ARGB_8888`): a background
/// from `darkColors` picked by the seed's Java `hashCode`, and the seed's initials in white, bold,
/// at 40% of the size, centred on the advance width and between the font's ascent and descent, as
/// Android's `Paint` centres them. Nothing is written to disk.
///
/// The font is the system's bold face, where Android's is `Typeface.DEFAULT_BOLD` (Roboto Bold),
/// so the glyphs and their metrics differ; the layout rules are Android's.
public final class AvatarRepositoryImpl: AvatarRepository {
  /// How many avatars the cache keeps: Android's `LruCache(50)`.
  static let cacheSize = 50

  /// The backgrounds a seed picks from, as `0xAARRGGBB`, in the order of Android's `darkColors`.
  static let darkColors: [UInt32] = [
    0xFF3D_5C93,  // Dark steel blue
    0xFF2F_4087,  // Dark navy blue
    0xFF80_2F45,  // Dark maroon
    0xFF34_594D,  // Dark teal
    0xFF5E_4A2A,  // Dark ochre
    0xFF41_522E,  // Dark olive
    0xFF52_2E41,  // Dark berry
    0xFF2E_4152,  // Dark slate
    0xFF55_3D2F,  // Dark brown
    0xFF3D_552F,  // Dark forest
    0xFF2F_3D55,  // Dark indigo
    0xFF55_2F3D,  // Dark wine
  ]

  /// The initials' colour.
  static let textColor: UInt32 = 0xFFFF_FFFF

  /// A cache entry's key: the seed, compared code unit by code unit, and the size. Android keys
  /// by the text `"<seed>_<size>"`, which tells the same pairs apart.
  private struct CacheKey: Hashable, Sendable {
    let seed: CodeUnitKey
    let size: Int
  }

  private let cache = OSAllocatedUnfairLock(
    initialState: LeastRecentlyUsedCache<CacheKey, CGImage>(
      capacity: AvatarRepositoryImpl.cacheSize))

  public init() {}

  /// The letter avatar of `seed`, `size` pixels square: from the cache when it holds one, else
  /// drawn and cached.
  ///
  /// Nil, as Android's catch of any exception gives null, when `size` is not positive or beyond
  /// Kotlin's `Int`, when the seed's hash is `Int.MIN_VALUE` (such as "polygenelubricants"), which
  /// Kotlin's `abs` leaves negative and the colour list refuses as an index, and when the drawing
  /// cannot be made.
  public func generateAvatar(seed: String, size: Int) async throws -> CGImage? {
    let cacheKey = CacheKey(seed: CodeUnitKey(seed), size: size)

    if let cachedImage = cache.withLock({ $0.value(for: cacheKey) }) {
      return cachedImage
    }

    guard let image = Self.createLetterAvatar(seed, size: size) else { return nil }

    cache.withLock { $0.put(image, for: cacheKey) }
    return image
  }

  public func clearCache() {
    cache.withLock { $0.removeAll() }
  }

  /// The avatar of `displayName`, or nil where Android's drawing throws.
  static func createLetterAvatar(_ displayName: String, size: Int) -> CGImage? {
    // Android's `Bitmap.createBitmap` refuses a size that is not positive
    guard size > 0, size <= Int(Int32.max),
      let backgroundColor = colorFromSeed(displayName),
      let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
      let context = CGContext(
        data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
        space: colorSpace, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
    else { return nil }
    context.setShouldAntialias(true)

    let initials = getInitials(displayName)

    let side = CGFloat(size)
    context.setFillColor(cgColor(backgroundColor))
    context.fill(CGRect(x: 0, y: 0, width: side, height: side))

    // Draw the text: 40% of the avatar's size
    let textSize = CGFloat(Float(size) * 0.4)
    let font =
      CTFontCreateUIFontForLanguage(.emphasizedSystem, textSize, nil)
      ?? CTFontCreateWithName("Helvetica-Bold" as CFString, textSize, nil)
    let text = NSAttributedString(
      string: initials,
      attributes: [
        NSAttributedString.Key(kCTFontAttributeName as String): font,
        NSAttributedString.Key(kCTForegroundColorAttributeName as String): cgColor(textColor),
      ])
    let line = CTLineCreateWithAttributedString(text as CFAttributedString)
    let width = CGFloat(CTLineGetTypographicBounds(line, nil, nil, nil))

    // Centred on the advance width, as `Paint.Align.CENTER`, with the baseline where Android puts
    // it, `size / 2 - (descent + ascent) / 2` from the top with Android's ascent negative: half
    // the ascent less the descent below the middle, measured upward here.
    let ascent = CTFontGetAscent(font)
    let descent = CTFontGetDescent(font)
    context.textPosition = CGPoint(x: side / 2 - width / 2, y: side / 2 - (ascent - descent) / 2)
    CTLineDraw(line, context)

    return context.makeImage()
  }

  /// The initials of `displayName`: "?" for a blank name, else the first code unit of its first
  /// word, and of its second when there is one, uppercased by Kotlin's `uppercase()` (full
  /// mapping, so `ß` is `SS`).
  ///
  /// The name is trimmed of Kotlin's whitespace and split at each run of Android's regular
  /// expression `\s`, Unicode's White_Space (ICU runs Android's `java.util.regex`), keeping an
  /// empty word at either end as Kotlin's `split` does. A word's first code unit that is half of a
  /// surrogate pair (an emoji) gives no initial, since a Swift string cannot hold half a pair
  /// (`AndroidText.prefix(_:utf16Units:)`).
  static func getInitials(_ displayName: String) -> String {
    if AndroidText.isBlank(displayName) { return "?" }

    let words = splitAtRegexSpace(KotlinText.trim(displayName))

    switch words.count {
    case 1:
      // One word: its first letter
      return firstUnit(of: words[0]).uppercased()
    case 2...:
      // Two or more words: the first letter of the first two
      return (firstUnit(of: words[0]) + firstUnit(of: words[1])).uppercased()
    default:
      return "?"
    }
  }

  /// The colour of `seed`: Java's `String.hashCode` of it, its absolute value by Kotlin's `abs`,
  /// modulo the number of colours; nil for a hash of `Int.MIN_VALUE`, whose `abs` stays negative
  /// and whose remainder, -8, is no index.
  static func colorFromSeed(_ seed: String) -> UInt32? {
    let hash = javaHashCode(seed)
    let magnitude = hash == .min ? hash : abs(hash)
    let colorIndex = Int(magnitude % Int32(darkColors.count))
    guard colorIndex >= 0 else { return nil }
    return darkColors[colorIndex]
  }

  /// Java's `String.hashCode`: `31 * h + c` over the UTF-16 code units, in 32-bit arithmetic.
  static func javaHashCode(_ string: String) -> Int32 {
    string.utf16.reduce(Int32(0)) { hash, unit in hash &* 31 &+ Int32(unit) }
  }

  /// `text` split at each run of `\s` code units, the empty words at the ends kept: Kotlin's
  /// `split(Regex("\\s+"))`.
  private static func splitAtRegexSpace(_ text: String) -> [String] {
    let units = Array(text.utf16)
    var words: [String] = []
    var wordStart = 0
    var index = 0
    while index < units.count {
      guard isRegexSpace(units[index]) else {
        index += 1
        continue
      }
      words.append(String(decoding: units[wordStart..<index], as: UTF16.self))
      while index < units.count && isRegexSpace(units[index]) { index += 1 }
      wordStart = index
    }
    words.append(String(decoding: units[wordStart...], as: UTF16.self))
    return words
  }

  /// Android's regular expression `\s` on one code unit: Unicode's White_Space, as ICU reads it.
  /// A surrogate is not white space.
  private static func isRegexSpace(_ unit: UInt16) -> Bool {
    Unicode.Scalar(unit)?.properties.isWhitespace ?? false
  }

  /// Kotlin's `take(1)` of `word`.
  private static func firstUnit(of word: String) -> String {
    AndroidText.prefix(word, utf16Units: 1)
  }

  /// `argb` as an sRGB colour.
  private static func cgColor(_ argb: UInt32) -> CGColor {
    func channel(_ shift: UInt32) -> CGFloat {
      CGFloat((argb >> shift) & 0xFF) / 255
    }
    return CGColor(srgbRed: channel(16), green: channel(8), blue: channel(0), alpha: channel(24))
  }
}

/// A cache of at most `capacity` values that evicts the least recently used one first: Android's
/// `LruCache`, each entry of size one. A read and a write both make the entry the most recent.
struct LeastRecentlyUsedCache<Key: Hashable & Sendable, Value: Sendable>: Sendable {
  let capacity: Int
  private var values: [Key: Value] = [:]
  /// The keys, the least recently used first.
  private var order: [Key] = []

  init(capacity: Int) {
    self.capacity = capacity
  }

  /// The number of values held.
  var count: Int { values.count }

  /// The value under `key`, made the most recent, or nil.
  mutating func value(for key: Key) -> Value? {
    guard let value = values[key] else { return nil }
    touch(key)
    return value
  }

  /// Holds `value` under `key` as the most recent, evicting the least recent beyond `capacity`.
  mutating func put(_ value: Value, for key: Key) {
    values[key] = value
    touch(key)
    while order.count > capacity {
      values.removeValue(forKey: order.removeFirst())
    }
  }

  mutating func removeAll() {
    values.removeAll()
    order.removeAll()
  }

  private mutating func touch(_ key: Key) {
    if let index = order.firstIndex(of: key) { order.remove(at: index) }
    order.append(key)
  }
}
