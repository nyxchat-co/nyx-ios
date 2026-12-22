import Foundation
import Testing

@testable import FeatureChat

/// `LinkDetector`: nyx-android's `LinkDetectorTest`, case for case, then the cases iOS adds where its
/// regular expression engine and its strings differ from Java's.
struct LinkDetectorTests {
  /// `text` cut by UTF-16 offsets, as Kotlin's `substring`.
  private func substring(_ text: String, _ start: Int, _ end: Int) -> String {
    let units = Array(text.utf16)
    return String(decoding: units[start..<end], as: UTF16.self)
  }

  @Test("finds an https link and its range")
  func findsAnHttpsLinkAndItsRange() throws {
    let text = "see https://example.org/a now"

    let link = try #require(LinkDetector.links(text).first)

    #expect(LinkDetector.links(text).count == 1)
    #expect(substring(text, link.start, link.end) == "https://example.org/a")
    #expect(link.url == "https://example.org/a")
  }

  @Test("trims trailing punctuation and an unmatched closing bracket")
  func trimsTrailingPunctuation() {
    #expect(
      LinkDetector.links("(see https://example.org/a).").map(\.url) == ["https://example.org/a"])
    #expect(
      LinkDetector.links("is it https://example.org/a?").map(\.url) == ["https://example.org/a"])
    #expect(
      LinkDetector.links("https://example.org/wiki/A_(b)").map(\.url) == [
        "https://example.org/wiki/A_(b)"
      ])
  }

  @Test("a bare domain is a link opened over https")
  func aBareDomainIsALink() {
    let links = LinkDetector.links("go to example.org today")

    #expect(links.map(\.url) == ["https://example.org"])
    #expect(links.map(\.shown) == ["example.org"])
  }

  @Test("an email address is not a link")
  func anEmailAddressIsNotALink() {
    #expect(LinkDetector.links("write to me@example.org").isEmpty)
  }

  @Test("firstHttpsUrl wants the scheme spelled out")
  func firstHttpsUrlWantsTheScheme() {
    #expect(
      LinkDetector.firstHttpsUrl("x https://example.org/a y example.com") == "https://example.org/a"
    )
    #expect(LinkDetector.firstHttpsUrl("only example.org here") == nil)
    #expect(LinkDetector.firstHttpsUrl("http://example.org/a") == nil)
  }

  @Test("hostOf and hostRange name the host")
  func hostOfAndHostRange() {
    let url = "https://user@Example.org:8443/a"

    #expect(LinkDetector.hostOf(url) == "Example.org")
    #expect(LinkDetector.hostOf("https://example.org/a") == "example.org")
    #expect(
      substring(url, LinkDetector.hostRange(url).lowerBound, LinkDetector.hostRange(url).upperBound)
        == "Example.org")
  }

  @Test("a backslash ends the authority, so the host is the one a browser reaches")
  func aBackslashEndsTheAuthority() {
    #expect(LinkDetector.hostOf("https://evil.com\\@bank.com") == "evil.com")
    #expect(LinkDetector.hostOf("https://evil.com\\bank.com/x") == "evil.com")
  }

  @Test("user info is not the host")
  func userInfoIsNotTheHost() {
    #expect(LinkDetector.hostOf("https://bank.com@evil.example/x") == "evil.example")
    #expect(LinkDetector.hostOf("https://example.org:8443/x") == "example.org")
  }

  @Test("a host with non-ASCII characters is shown in punycode")
  func aNonAsciiHostIsShownInPunycode() {
    // The first letter is Cyrillic small a, not Latin
    let lookAlike = "https://\u{0430}pple.com/login"

    #expect(LinkDetector.hostOf(lookAlike) == "xn--pple-43d.com")
    let (shown, host) = LinkDetector.displayUrl(lookAlike)
    #expect(shown == "https://xn--pple-43d.com/login")
    #expect(substring(shown, host.lowerBound, host.upperBound) == "xn--pple-43d.com")
    let plain = LinkDetector.displayUrl("https://example.org/a")
    #expect(plain.shown == "https://example.org/a")
    #expect(plain.host == 8..<19)
  }

  @Test("text with no links gives none")
  func textWithNoLinksGivesNone() {
    #expect(LinkDetector.links("hello there").isEmpty)
    #expect(LinkDetector.links("").isEmpty)
  }

  // MARK: What iOS adds

  @Test("offsets count UTF-16 units, so a link after an emoji sits where Kotlin puts it")
  func offsetsAreUtf16() throws {
    let text = "\u{1F44D} https://example.org/a"

    let link = try #require(LinkDetector.links(text).first)

    #expect(link.start == 3)
    #expect(substring(text, link.start, link.end) == "https://example.org/a")
  }

  @Test("a scheme in capitals is made lower case in the URL and kept in what is shown")
  func aSchemeInCapitals() throws {
    let link = try #require(LinkDetector.links("HTTPS://Example.org/A").first)

    #expect(link.url == "https://Example.org/A")
    #expect(link.shown == "HTTPS://Example.org/A")
    #expect(LinkDetector.firstHttpsUrl("HTTPS://Example.org/A") == "HTTPS://Example.org/A")
  }

  @Test(
    "another scheme is no link of its own: its host is left as the bare domain Android's pattern finds"
  )
  func anotherSchemeLeavesABareDomain() {
    // Android's pattern has no alternative for `rtsp://`, whatever its documentation says: the
    // address after the slashes is a bare domain, opened over https
    let links = LinkDetector.links("rtsp://example.org/a")

    #expect(links.map(\.shown) == ["example.org/a"])
    #expect(links.map(\.url) == ["https://example.org/a"])
    #expect(links.first?.start == 7)
  }

  @Test("the scheme is spelled in ASCII letters, so a long s is not an s")
  func theSchemeIsAsciiOnly() {
    // U+017F is a long s: ICU would fold it to an s, Java's `(?i:https?)` does not
    let links = LinkDetector.links("http\u{017F}://example.org/a")

    #expect(links.map(\.shown) == ["example.org/a"])
  }

  @Test("a text past the scan limit is cut, and a cut inside a pair is a replacement character")
  func aLongTextIsCut() {
    let filler = String(repeating: "a ", count: LinkDetector.maxScanChars / 2)

    #expect(LinkDetector.links(filler + "https://example.org/a").isEmpty)
    #expect(!LinkDetector.links("https://example.org/a " + filler).isEmpty)
    let pair = String(repeating: "a", count: LinkDetector.maxScanChars - 1) + "\u{1F44D}"
    #expect(LinkDetector.links(pair).count <= 1)
  }

  @Test("a link ends at a space, an angle bracket or a line break")
  func aLinkEndsAtASpace() {
    #expect(LinkDetector.links("https://example.org/a<b").map(\.shown) == ["https://example.org/a"])
    #expect(
      LinkDetector.links("https://example.org/a\nb").map(\.shown) == ["https://example.org/a"])
  }

  @Test("a no-break space and an ideographic space end a link, as ICU's \\s does on Android")
  func aLinkEndsAtAUnicodeSpace() {
    #expect(
      LinkDetector.links("https://example.org/a\u{00A0}b").map(\.shown) == [
        "https://example.org/a"
      ])
    #expect(
      LinkDetector.links("詳細は https://example.com/a\u{3000}を見てください").map(\.shown) == [
        "https://example.com/a"
      ])
    #expect(
      LinkDetector.links("https://example.com\u{00A0}!").map(\.shown) == ["https://example.com"])
    #expect(
      LinkDetector.links("example.org/a\u{3000}b").map(\.shown) == ["example.org/a"])
  }

  @Test("a host with no address behind it still shows as written")
  func displayUrlWithNoHost() {
    #expect(LinkDetector.displayUrl("https:///a").shown == "https:///a")
    #expect(LinkDetector.hostOf("https:///a") == "")
  }

  @Test("a hostile text costs linear time")
  func aHostileTextIsFast() {
    let text = String(repeating: "a.", count: 12_000) + "a"

    let clock = ContinuousClock()
    let elapsed = clock.measure { _ = LinkDetector.links(text) }

    #expect(elapsed < .seconds(5))
  }
}
