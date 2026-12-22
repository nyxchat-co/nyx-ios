import NyxFoundation
import Testing

@testable import NyxProtocol

/// The port of nyx-android's `LinkPreviewCodecTest`: the `link_preview` object and the rules a
/// receiver holds it to (`docs/protocols/whistles.md`, "Messages, receipts and the ratchet"), under
/// its test names. `LinkPreviewFixtureTests` holds the same codec to what Android's own code wrote
/// for a wider set of inputs.
struct LinkPreviewCodecTests {
  private let url = "https://example.org/a"
  private var text: String { "look: \(url)" }
  private let jpeg: [UInt8] = [0xFF, 0xD8, 0xFF, 0xE0, 0, 16, 74, 70]

  /// The object of a preview whose members are given as they are, a member of any JSON type, or
  /// absent where it is nil.
  private func json(
    url: JSONValue? = "https://example.org/a",
    title: JSONValue? = "Example",
    description: JSONValue? = "A page",
    thumb: JSONValue? = nil,
    withThumb: Bool = true
  ) -> JSONObject {
    var object = JSONObject()
    if let url { object["url"] = url }
    if let title { object["title"] = title }
    if let description { object["description"] = description }
    if let thumb {
      object["thumb"] = thumb
    } else if withThumb {
      object["thumb"] = .string(JavaBase64.encode(jpeg))
    }
    return object
  }

  private func base64(_ bytes: [UInt8]) -> JSONValue { .string(JavaBase64.encode(bytes)) }

  @Test("a preview survives toJson and decode")
  func aPreviewSurvivesToJsonAndDecode() {
    let preview = LinkPreview(url: url, title: "Example", pageDescription: "A page", thumb: jpeg)

    let back = LinkPreviewCodec.decode(
      LinkPreviewCodec.toJSON(preview), text: text, isWhistle: false)

    #expect(back == preview)
  }

  @Test("toJson sends no site and leaves out what the preview lacks")
  func toJsonSendsNoSite() {
    let wire = LinkPreviewCodec.toJSON(LinkPreview(url: url, title: "Example"))

    #expect(Set(wire.keys) == ["url", "title"])
  }

  @Test("toJson cuts the title and description to their limits by code points")
  func toJsonCutsTheTitleAndDescription() throws {
    let title = String(repeating: "😀", count: 250)
    let description = String(repeating: "d", count: 400)

    let wire = LinkPreviewCodec.toJSON(
      LinkPreview(url: url, title: title, pageDescription: description))

    #expect(try wire.getString("title").unicodeScalars.count == 200)
    #expect(try wire.getString("description").utf16.count == 300)
  }

  @Test("toJson removes U+0000 from every string")
  func toJsonRemovesNul() throws {
    let wire = LinkPreviewCodec.toJSON(
      LinkPreview(
        url: "https://exam\u{0}ple.org/a", title: "Ti\u{0}tle", pageDescription: "de\u{0}sc"))

    #expect(try wire.getString("url") == "https://example.org/a")
    #expect(try wire.getString("title") == "Title")
    #expect(try wire.getString("description") == "desc")
  }

  @Test("a receiver removes U+0000 from every string too")
  func aReceiverRemovesNul() {
    let preview = LinkPreviewCodec.decode(
      json(title: "Ti\u{0}tle", description: "de\u{0}sc"), text: text, isWhistle: false)

    #expect(preview?.title == "Title")
    #expect(preview?.pageDescription == "desc")
  }

  @Test("toJson leaves out a thumbnail over the limit or that is not a JPEG")
  func toJsonLeavesOutABadThumbnail() {
    let big: [UInt8] =
      [0xFF, 0xD8, 0xFF] + [UInt8](repeating: 0, count: LinkPreviewCodec.maxThumbBytes)
    let png: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0, 0, 0, 0]

    #expect(!LinkPreviewCodec.toJSON(LinkPreview(url: url, title: "T", thumb: big)).has("thumb"))
    #expect(!LinkPreviewCodec.toJSON(LinkPreview(url: url, title: "T", thumb: png)).has("thumb"))
  }

  @Test("a whistle thread drops the whole preview")
  func aWhistleThreadDropsTheWholePreview() {
    #expect(LinkPreviewCodec.decode(json(), text: text, isWhistle: true) == nil)
  }

  @Test("a url that is not https is dropped")
  func aUrlThatIsNotHttpsIsDropped() {
    for bad in [
      "http://example.org/a", "ftp://example.org/a", "example.org/a", "https://",
      "javascript:alert(1)",
    ] {
      #expect(
        LinkPreviewCodec.decode(json(url: .string(bad)), text: "x \(bad) y", isWhistle: false)
          == nil, "\(bad)")
    }
  }

  @Test("a url that does not occur verbatim in the text is dropped")
  func aUrlThatDoesNotOccurVerbatimIsDropped() {
    #expect(
      LinkPreviewCodec.decode(json(), text: "see https://example.org/b", isWhistle: false) == nil)
    #expect(
      LinkPreviewCodec.decode(json(), text: "see HTTPS://EXAMPLE.ORG/A", isWhistle: false) == nil)
  }

  @Test(
    "a url that occurs only as canonically equivalent text is dropped, as Kotlin's contains has it")
  func aCanonicallyEquivalentUrlIsDropped() {
    let composed = "https://example.org/\u{E9}"
    let decomposed = "https://example.org/e\u{301}"

    #expect(
      LinkPreviewCodec.decode(json(url: .string(composed)), text: decomposed, isWhistle: false)
        == nil)
    #expect(
      LinkPreviewCodec.decode(
        json(url: .string(composed)), text: "see \(composed)", isWhistle: false)
        != nil)
  }

  @Test("a url over 2048 characters is dropped")
  func aUrlOver2048CharactersIsDropped() {
    let long = "https://example.org/" + String(repeating: "a", count: 2_040)

    #expect(LinkPreviewCodec.decode(json(url: .string(long)), text: long, isWhistle: false) == nil)
  }

  @Test("a blank or missing title drops the preview")
  func aBlankOrMissingTitleDropsThePreview() {
    #expect(LinkPreviewCodec.decode(json(title: "   "), text: text, isWhistle: false) == nil)
    #expect(LinkPreviewCodec.decode(json(title: nil), text: text, isWhistle: false) == nil)
    #expect(LinkPreviewCodec.decode(json(title: .integer(5)), text: text, isWhistle: false) == nil)
  }

  @Test("an over-long title or description is cut, not dropped")
  func anOverLongTitleOrDescriptionIsCut() {
    let preview = LinkPreviewCodec.decode(
      json(
        title: .string(String(repeating: "t", count: 500)),
        description: .string(String(repeating: "d", count: 900))),
      text: text, isWhistle: false)

    #expect(preview?.title.utf16.count == 200)
    #expect(preview?.pageDescription?.utf16.count == 300)
  }

  @Test("a thumbnail over 32768 bytes drops the whole preview")
  func aThumbnailOver32768BytesDropsTheWholePreview() {
    let big: [UInt8] = [0xFF, 0xD8, 0xFF] + [UInt8](repeating: 0, count: 32_768)

    #expect(LinkPreviewCodec.decode(json(thumb: base64(big)), text: text, isWhistle: false) == nil)
  }

  @Test("a thumbnail of exactly 32768 bytes is kept")
  func aThumbnailOfExactly32768BytesIsKept() {
    let exact: [UInt8] = [0xFF, 0xD8, 0xFF] + [UInt8](repeating: 0, count: 32_768 - 3)

    let preview = LinkPreviewCodec.decode(
      json(thumb: base64(exact)), text: text, isWhistle: false)

    #expect(preview != nil)
    #expect(preview?.thumb == exact)
  }

  @Test("a thumbnail that is not a JPEG or not base64 drops the whole preview")
  func aThumbnailThatIsNotAJpegDropsThePreview() {
    let png: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]

    #expect(LinkPreviewCodec.decode(json(thumb: base64(png)), text: text, isWhistle: false) == nil)
    #expect(
      LinkPreviewCodec.decode(json(thumb: "not base64 !!"), text: text, isWhistle: false) == nil)
    #expect(LinkPreviewCodec.decode(json(thumb: .integer(12)), text: text, isWhistle: false) == nil)
  }

  @Test("a missing thumbnail and description are fine")
  func aMissingThumbnailAndDescriptionAreFine() {
    let preview = LinkPreviewCodec.decode(
      json(description: nil, withThumb: false), text: text, isWhistle: false)

    #expect(preview?.thumb == nil)
    #expect(preview?.pageDescription == nil)
    #expect(preview?.title == "Example")
  }

  @Test(
    "the database keeps the url, title, description and whether there is a thumbnail, but not the thumbnail"
  )
  func theDatabaseKeepsEverythingButTheThumbnail() throws {
    let preview = LinkPreview(url: url, title: "Example", pageDescription: "A page", thumb: jpeg)

    let stored = try #require(LinkPreviewCodec.encodeStored(preview))

    #expect(!(try JSONObject(parsing: stored)).has("thumb"))
    let back = LinkPreviewCodec.decodeStored(stored)
    #expect(back?.url == url)
    #expect(back?.title == "Example")
    #expect(back?.pageDescription == "A page")
    #expect(back?.thumb == nil)
    #expect(back?.hasThumb == true)
    let plain = LinkPreviewCodec.encodeStored(LinkPreview(url: url, title: "Example"))
    #expect(LinkPreviewCodec.decodeStored(plain)?.hasThumb != true)
    #expect(LinkPreviewCodec.decodeStored(nil) == nil)
    #expect(LinkPreviewCodec.decodeStored("garbage") == nil)
  }

  @Test("a url with a backslash or user info is dropped, by the receiver and the sender's check")
  func aUrlWithABackslashOrUserInfoIsDropped() {
    for bad in [
      "https://evil.com\\@bank.com",
      "https://evil.com\\bank.com/x",
      "https://bank.com@evil.example/x",
      "https://user:pw@example.org/a",
      "https://example.org/a\\b",
    ] {
      #expect(!LinkPreviewCodec.isPreviewableUrl(bad), "\(bad)")
      #expect(
        LinkPreviewCodec.decode(json(url: .string(bad)), text: "x \(bad) y", isWhistle: false)
          == nil, "\(bad)")
    }
    // An @ after the authority is only a path
    #expect(LinkPreviewCodec.isPreviewableUrl("https://example.org/@user"))
    #expect(LinkPreviewCodec.isPreviewableUrl("https://example.org/a?e=a@b"))
  }

  @Test(
    "strips bidi and format characters from the title and description, and turns controls into spaces"
  )
  func stripsBidiAndFormatCharacters() {
    let preview = LinkPreviewCodec.decode(
      json(
        title: "Pay\u{202E}pal\u{200B}\u{2066}x\u{FEFF}", description: "a\nb\u{202E}c"),
      text: text, isWhistle: false)

    #expect(preview?.title == "Paypalx")
    #expect(preview?.pageDescription == "a bc")
  }

  @Test("toString says nothing about the page")
  func toStringSaysNothingAboutThePage() {
    let described = String(
      describing: LinkPreview(
        url: url, title: "Secret title", pageDescription: "Secret description", thumb: jpeg))
    let dumped = String(reflecting: LinkPreview(url: url, title: "Secret title"))
    var reflected = ""
    dump(
      LinkPreview(url: url, title: "Secret title", pageDescription: "Secret description"),
      to: &reflected)

    for text in [described, dumped, reflected] {
      #expect(!text.contains("example"))
      #expect(!text.contains("Secret"))
    }
  }
}
