import Foundation
import Testing

@testable import NyxDesignSystem

/// `AvatarInitials` against values worked out by hand from `AvatarImage.kt`, as a device runs it,
/// and Java's `String.hashCode` against values Java gives.
struct AvatarInitialsTests {
  private let avatarPalette = NyxPalette.dark.avatarPalette

  @Test("a blank name, or one without a letter, is a question mark")
  func noLetters() {
    #expect(AvatarInitials.initials(for: "") == "?")
    #expect(AvatarInitials.initials(for: "   ") == "?")
    #expect(AvatarInitials.initials(for: "123") == "?")
    #expect(AvatarInitials.initials(for: "12 34") == "?")
    #expect(AvatarInitials.initials(for: "\u{1F600}") == "?")
  }

  @Test("one word gives its first letter, upper-cased")
  func oneWord() {
    #expect(AvatarInitials.initials(for: "ana") == "A")
    #expect(AvatarInitials.initials(for: "  bob  ") == "B")
    #expect(AvatarInitials.initials(for: "42nd") == "N")
    #expect(AvatarInitials.initials(for: "élan") == "É")
  }

  @Test("two or more words give the first letters of the first two words that have one")
  func words() {
    #expect(AvatarInitials.initials(for: "Ana Marić") == "AM")
    #expect(AvatarInitials.initials(for: "ana  marić jones") == "AM")
    #expect(AvatarInitials.initials(for: "123 ana") == "A")
    #expect(AvatarInitials.initials(for: "123 ana bell") == "AB")
    #expect(AvatarInitials.initials(for: "Ana\tMarić") == "AM")
    #expect(AvatarInitials.initials(for: "Ana\nMarić") == "AM")
  }

  @Test("Unicode's spaces split words, as Android's \\s, which ICU reads as White_Space")
  func unicodeSpaces() {
    #expect(AvatarInitials.initials(for: "Ana\u{A0}Marić") == "AM")
    #expect(AvatarInitials.initials(for: "Ana\u{2003}Marić") == "AM")
    #expect(AvatarInitials.initials(for: "山田\u{3000}太郎") == "山太")
    #expect(AvatarInitials.initials(for: "Ana\u{B}Marić") == "AM")
    #expect(AvatarInitials.initials(for: "\u{A0}Ana\u{2003}") == "A")
    // U+0085 is white space but not Kotlin's whitespace: trim keeps it, and the empty word it
    // leaves has no letter.
    #expect(AvatarInitials.initials(for: "Ana\u{85}Marić") == "AM")
    #expect(AvatarInitials.initials(for: "\u{85}Ana\u{85}") == "A")
    // A zero-width space is a format character, not white space.
    #expect(AvatarInitials.initials(for: "Ana\u{200B}Marić") == "A")
  }

  @Test("the separators are exactly ICU's \\s, the engine of Android's Regex")
  func regexSpaceIsICU() throws {
    let scalars = (0...0xFFFF).compactMap { Unicode.Scalar(UInt32($0)) }
    var text = String.UnicodeScalarView()
    text.append(contentsOf: scalars)
    let string = String(text)
    // Every scalar here takes one code unit, so a match's offset is its scalar's index.
    let icu = try NSRegularExpression(pattern: "\\s")
      .matches(in: string, range: NSRange(location: 0, length: string.utf16.count))
      .map { UInt16(scalars[$0.range.location].value) }
    let ours = scalars.map { UInt16($0.value) }.filter(AvatarInitials.isRegexSpace)
    #expect(Set(ours) == Set(icu))
    #expect(ours.count == 25)
    #expect((0xD800...0xDFFF).allSatisfy { !AvatarInitials.isRegexSpace(UInt16($0)) })
  }

  @Test("a letter outside the Basic Multilingual Plane is two code units, neither a letter")
  func supplementaryLetter() {
    // U+1D400 MATHEMATICAL BOLD CAPITAL A.
    #expect(AvatarInitials.initials(for: "\u{1D400}na") == "N")
    #expect(AvatarInitials.initials(for: "\u{1F600}Ana") == "A")
  }

  @Test("upper-casing is Kotlin's Char.uppercase, which can give two letters")
  func uppercasing() {
    #expect(AvatarInitials.initials(for: "ßen") == "SS")
    #expect(AvatarInitials.initials(for: "ßen ana") == "SSA")
  }

  @Test("Java's String.hashCode, in 32-bit arithmetic over UTF-16")
  func javaHashCode() {
    #expect(AvatarInitials.javaHashCode("") == 0)
    #expect(AvatarInitials.javaHashCode("a") == 97)
    #expect(AvatarInitials.javaHashCode("hello") == 99_162_322)
    #expect(AvatarInitials.javaHashCode("polygenelubricants") == Int32.min)
    #expect(AvatarInitials.javaHashCode("日本") == 835_047)
    #expect(AvatarInitials.javaHashCode("Ana Marić") == -1_906_056_688)
  }

  @Test("the seed's hash, as a magnitude, modulo 12 picks the background")
  func seedColor() {
    let argb = { (seed: String) in AvatarInitials.backgroundColor(for: seed, in: avatarPalette).argb
    }
    #expect(argb("") == 0xFF3D_5C93)
    #expect(argb("a") == 0xFF2F_4087)
    #expect(argb("hello") == 0xFF2F_3D55)
    #expect(argb("日本") == 0xFF34_594D)
    #expect(argb("Ana Marić") == 0xFF5E_4A2A)
    #expect(argb("Bob Smith") == 0xFF3D_5C93)
  }

  @Test("a seed hashing to Int.MIN_VALUE, which crashes Android, picks the colour at 8")
  func minimumHash() {
    #expect(
      AvatarInitials.backgroundColor(for: "polygenelubricants", in: avatarPalette).argb
        == 0xFF55_3D2F)
  }

  @Test("the backgrounds are AvatarImage.kt's twelve, in order, in both palettes")
  func backgrounds() {
    #expect(NyxPalette.light.avatarPalette == avatarPalette)
    #expect(
      avatarPalette.map(\.argb) == [
        0xFF3D_5C93, 0xFF2F_4087, 0xFF80_2F45, 0xFF34_594D, 0xFF5E_4A2A, 0xFF41_522E,
        0xFF52_2E41, 0xFF2E_4152, 0xFF55_3D2F, 0xFF3D_552F, 0xFF2F_3D55, 0xFF55_2F3D,
      ]
    )
  }
}

/// `orgInitials`: the cases of nyx-android's `OrgInitialsTest`, and its separators.
struct OrgInitialsTests {
  @Test("a word without letters is skipped")
  func skipsWordsWithoutLetters() {
    #expect(orgInitials("— Daily Desk") == "DD")
  }

  @Test("a leading article still counts")
  func leadingArticle() {
    #expect(orgInitials("The Daily Desk") == "TD")
  }

  @Test("a name without letters falls back to a question mark")
  func noLetters() {
    #expect(orgInitials("— 123") == "?")
    #expect(orgInitials("") == "?")
    #expect(orgInitials("   ") == "?")
  }

  @Test("a single word gives a single initial")
  func singleWord() {
    #expect(orgInitials("reuters") == "R")
  }

  @Test("hyphens and underscores split words too; a no-break space does not")
  func separators() {
    #expect(orgInitials("daily-desk") == "DD")
    #expect(orgInitials("daily_desk") == "DD")
    #expect(orgInitials("Daily\u{A0}Desk") == "D")
    #expect(orgInitials("one two three") == "OT")
  }
}

/// `BadgeCountFormat`: "9+" above 9, and the circle below 10.
struct BadgeCountTests {
  @Test("counts up to 9 show as they are, above 9 as 9+")
  func text() {
    #expect(BadgeCountFormat.text(for: 1) == "1")
    #expect(BadgeCountFormat.text(for: 9) == "9")
    #expect(BadgeCountFormat.text(for: 10) == "9+")
    #expect(BadgeCountFormat.text(for: 12_345) == "9+")
  }

  @Test("a count below 10 is a circle, a longer one a pill")
  func singleDigit() {
    #expect(BadgeCountFormat.isSingleDigit(0))
    #expect(BadgeCountFormat.isSingleDigit(9))
    #expect(!BadgeCountFormat.isSingleDigit(10))
    #expect(!BadgeCountFormat.isSingleDigit(100))
  }
}
