import CoreGraphics
import NyxDesignSystem
import NyxDomain
import NyxTestSupport
import Testing

@testable import NyxData

/// `AvatarRepositoryImpl`, ported from nyx-android's `AvatarRepositoryImplTest`, which runs under
/// Robolectric: an avatar for every name and size it tries. The colour, the initials, the cache
/// and the sizes Android cannot draw, which it leaves untested, follow.
@Suite(.timeLimit(.minutes(1)))
struct AvatarRepositoryImplTests {
  private let repository = AvatarRepositoryImpl()

  // MARK: Ported from AvatarRepositoryImplTest

  @Test("generateAvatar returns bitmap for valid display name")
  func avatarForValidName() async throws {
    let result = try await repository.generateAvatar(seed: "John Doe", size: 128)

    let image = try #require(result)
    #expect(image.width == 128)
    #expect(image.height == 128)
  }

  @Test("generateAvatar produces deterministic results for same display name")
  func sameNameSameAvatar() async throws {
    let result1 = try #require(try await repository.generateAvatar(seed: "Alice Smith", size: 64))
    let result2 = try #require(try await repository.generateAvatar(seed: "Alice Smith", size: 64))

    #expect(result1.width == result2.width)
    #expect(result1.height == result2.height)
    #expect(try pixels(result1) == pixels(result2))
  }

  @Test("generateAvatar produces different results for different display names")
  func differentNamesDifferentAvatars() async throws {
    let result1 = try #require(try await repository.generateAvatar(seed: "Alice Johnson", size: 96))
    let result2 = try #require(try await repository.generateAvatar(seed: "Bob Smith", size: 96))

    #expect(result1.width == 96)
    #expect(result2.width == 96)
    #expect(try pixel(result1, x: 0, y: 0) != pixel(result2, x: 0, y: 0))
  }

  @Test("generateAvatar supports different sizes")
  func differentSizes() async throws {
    let smallResult = try #require(
      try await repository.generateAvatar(seed: "Sarah Connor", size: 32))
    let largeResult = try #require(
      try await repository.generateAvatar(seed: "Sarah Connor", size: 256))

    #expect(smallResult.width == 32)
    #expect(largeResult.width == 256)
  }

  @Test("caching works correctly for same seed and size")
  func cacheHit() async throws {
    let result1 = try #require(try await repository.generateAvatar(seed: "cache-test", size: 100))
    let result2 = try #require(try await repository.generateAvatar(seed: "cache-test", size: 100))

    #expect(result1.width == result2.width)
    // The second is the cached image itself
    #expect(result1 === result2)
  }

  @Test("clearCache removes cached avatars")
  func clearCacheDrawsAgain() async throws {
    let initialResult = try #require(
      try await repository.generateAvatar(seed: "clear-cache-test", size: 80))

    repository.clearCache()

    let afterClearResult = try #require(
      try await repository.generateAvatar(seed: "clear-cache-test", size: 80))
    #expect(afterClearResult !== initialResult)
    #expect(try pixels(afterClearResult) == pixels(initialResult))
  }

  @Test("handles empty display name gracefully")
  func emptyName() async throws {
    let result = try #require(try await repository.generateAvatar(seed: "", size: 64))

    #expect(result.width == 64)
    #expect(AvatarRepositoryImpl.getInitials("") == "?")
  }

  @Test("single word display name generates single letter avatar")
  func singleWord() async throws {
    let result = try #require(try await repository.generateAvatar(seed: "Madonna", size: 100))

    #expect(result.width == 100)
    #expect(AvatarRepositoryImpl.getInitials("Madonna") == "M")
  }

  @Test("multiple words display name generates two letter avatar")
  func multipleWords() async throws {
    let result = try #require(
      try await repository.generateAvatar(seed: "John Michael Smith Jr", size: 80))

    #expect(result.width == 80)
    #expect(AvatarRepositoryImpl.getInitials("John Michael Smith Jr") == "JM")
  }

  @Test("handles edge case sizes")
  func edgeSizes() async throws {
    let smallResult = try await repository.generateAvatar(seed: "edge-case-test", size: 1)
    let largeResult = try #require(
      try await repository.generateAvatar(seed: "edge-case-test", size: 512))

    #expect(smallResult?.width == 1)
    #expect(largeResult.width == 512)
  }

  // MARK: The colour

  @Test("the background is the palette colour Java's hashCode of the seed picks")
  func backgroundFromHashCode() async throws {
    // Java's hashCode of each seed, as Android computes it, and the colour it picks
    let vectors: [(seed: String, hash: Int32, argb: UInt32)] = [
      ("John Doe", -1_367_319_387, 0xFF34_594D),
      ("Bob Smith", -1_077_306_984, 0xFF3D_5C93),
      ("Madonna", -1_803_864_830, 0xFF80_2F45),
      ("", 0, 0xFF3D_5C93),
    ]
    for vector in vectors {
      #expect(AvatarRepositoryImpl.javaHashCode(vector.seed) == vector.hash)
      #expect(AvatarRepositoryImpl.colorFromSeed(vector.seed) == vector.argb)
      let image = try #require(try await repository.generateAvatar(seed: vector.seed, size: 40))
      #expect(try pixel(image, x: 0, y: 0) == rgba(vector.argb))
      #expect(try pixel(image, x: 39, y: 39) == rgba(vector.argb))
    }
  }

  @Test("a seed hashing to Int.MIN_VALUE gives no avatar, as Android's index -8 throws")
  func minimumHashGivesNoAvatar() async throws {
    #expect(AvatarRepositoryImpl.javaHashCode("polygenelubricants") == .min)
    #expect(AvatarRepositoryImpl.colorFromSeed("polygenelubricants") == nil)

    #expect(try await repository.generateAvatar(seed: "polygenelubricants", size: 64) == nil)
  }

  @Test("the palette is the design system's")
  func paletteMatchesDesignSystem() {
    #expect(AvatarRepositoryImpl.darkColors == NyxPalette.dark.avatarPalette.map(\.argb))
  }

  // MARK: The initials

  @Test("the initials follow Android's trim, split and uppercase")
  func initials() {
    #expect(AvatarRepositoryImpl.getInitials("John Doe") == "JD")
    #expect(AvatarRepositoryImpl.getInitials("   ") == "?")
    #expect(AvatarRepositoryImpl.getInitials("\t\n") == "?")
    #expect(AvatarRepositoryImpl.getInitials("  ana   maria ") == "AM")
    // A no-break and an ideographic space are \s to ICU
    #expect(AvatarRepositoryImpl.getInitials("ana\u{00A0}maria") == "AM")
    #expect(AvatarRepositoryImpl.getInitials("ana\u{3000}maria") == "AM")
    // Kotlin's uppercase() maps in full: ß is SS
    #expect(AvatarRepositoryImpl.getInitials("\u{DF}tefan") == "SS")
    #expect(AvatarRepositoryImpl.getInitials("\u{3C3}\u{3C9}") == "\u{3A3}")
    #expect(AvatarRepositoryImpl.getInitials("1 2") == "12")
    // The first unit of an emoji is half a pair, which a Swift string cannot hold
    #expect(AvatarRepositoryImpl.getInitials("\u{1F600} smile") == "S")
    // Decomposed: the first code unit is the base letter alone
    #expect(AvatarRepositoryImpl.getInitials("e\u{301}va") == "E")
  }

  @Test("the initials are drawn in white on the background")
  func initialsAreWhite() async throws {
    let image = try #require(try await repository.generateAvatar(seed: "John Doe", size: 128))

    let all = try pixels(image)
    let white = all.filter { $0 == rgba(AvatarRepositoryImpl.textColor) }
    #expect(white.count > 100)
    #expect(all.allSatisfy { $0.alpha == 255 })
  }

  // MARK: The sizes Android cannot draw

  @Test("a size that is not positive, or beyond Kotlin's Int, gives no avatar")
  func invalidSizes() async throws {
    #expect(try await repository.generateAvatar(seed: "John Doe", size: 0) == nil)
    #expect(try await repository.generateAvatar(seed: "John Doe", size: -1) == nil)
    #expect(try await repository.generateAvatar(seed: "John Doe", size: Int(Int32.max) + 1) == nil)
  }

  // MARK: The cache

  @Test("the cache keys by seed and size, and seeds by code units")
  func cacheKeys() async throws {
    let small = try #require(try await repository.generateAvatar(seed: "\u{E9}va", size: 40))
    let large = try #require(try await repository.generateAvatar(seed: "\u{E9}va", size: 41))
    let decomposed = try #require(
      try await repository.generateAvatar(seed: "e\u{301}va", size: 40))

    #expect(small !== large)
    #expect(small !== decomposed)
    #expect(try await repository.generateAvatar(seed: "\u{E9}va", size: 40) === small)
  }

  @Test("the cache keeps the 50 most recently used avatars")
  func cacheEvictsLeastRecentlyUsed() async throws {
    let first = try #require(try await repository.generateAvatar(seed: "seed-0", size: 8))
    let second = try #require(try await repository.generateAvatar(seed: "seed-1", size: 8))
    for index in 2..<50 {
      _ = try await repository.generateAvatar(seed: "seed-\(index)", size: 8)
    }
    // Reading the first makes it the most recent, so the 51st evicts the second
    #expect(try await repository.generateAvatar(seed: "seed-0", size: 8) === first)
    _ = try await repository.generateAvatar(seed: "seed-50", size: 8)

    #expect(try await repository.generateAvatar(seed: "seed-0", size: 8) === first)
    #expect(try await repository.generateAvatar(seed: "seed-1", size: 8) !== second)
  }

  @Test("LeastRecentlyUsedCache evicts the least recently read or written")
  func leastRecentlyUsedCache() {
    var cache = LeastRecentlyUsedCache<String, Int>(capacity: 2)
    cache.put(1, for: "a")
    cache.put(2, for: "b")
    #expect(cache.value(for: "a") == 1)

    cache.put(3, for: "c")

    #expect(cache.count == 2)
    #expect(cache.value(for: "b") == nil)
    #expect(cache.value(for: "a") == 1)
    #expect(cache.value(for: "c") == 3)

    cache.put(4, for: "a")
    cache.put(5, for: "d")
    #expect(cache.value(for: "a") == 4)
    #expect(cache.value(for: "c") == nil)

    cache.removeAll()
    #expect(cache.count == 0)
  }

  // MARK: Helpers

  /// A pixel as 8-bit sRGB channels.
  private struct RGBA: Hashable {
    let red: UInt8
    let green: UInt8
    let blue: UInt8
    let alpha: UInt8
  }

  private func rgba(_ argb: UInt32) -> RGBA {
    RGBA(
      red: UInt8(truncatingIfNeeded: argb >> 16), green: UInt8(truncatingIfNeeded: argb >> 8),
      blue: UInt8(truncatingIfNeeded: argb), alpha: UInt8(truncatingIfNeeded: argb >> 24))
  }

  /// Every pixel of `image`, row by row from the top, redrawn in 8-bit sRGB.
  private func pixels(_ image: CGImage) throws -> [RGBA] {
    let width = image.width
    let height = image.height
    var bytes = [UInt8](repeating: 0, count: width * height * 4)
    let colorSpace = try #require(CGColorSpace(name: CGColorSpace.sRGB))
    let drawn = bytes.withUnsafeMutableBytes { buffer -> Bool in
      guard
        let context = CGContext(
          data: buffer.baseAddress, width: width, height: height, bitsPerComponent: 8,
          bytesPerRow: width * 4, space: colorSpace,
          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)
      else { return false }
      context.draw(image, in: CGRect(x: 0, y: 0, width: width, height: height))
      return true
    }
    #expect(drawn)
    return stride(from: 0, to: bytes.count, by: 4).map { index in
      RGBA(
        red: bytes[index], green: bytes[index + 1], blue: bytes[index + 2],
        alpha: bytes[index + 3])
    }
  }

  /// The pixel of `image` at `x`, `y`, from the top left.
  private func pixel(_ image: CGImage, x: Int, y: Int) throws -> RGBA {
    try pixels(image)[y * image.width + x]
  }
}
