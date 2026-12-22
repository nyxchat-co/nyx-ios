import Foundation
import NyxFoundation
import Testing

@testable import NyxProtocol

/// The link preview codec, and the body it travels in, against `link_preview_fixture.json`, what
/// nyx-android's own `LinkPreviewCodec` and `ReplyToCodec` (compiled by
/// `scripts/fixtures/transport/generate.sh`, on Android's org.json) answered for each input. Text
/// is compared by its UTF-8 bytes, never with `String` equality, which takes canonically
/// equivalent text for the same.
struct LinkPreviewFixtureTests {
  struct Preview: Decodable {
    let url: String
    let title: String
    let description: String?
    let thumb: String?
    let hasThumb: Bool

    /// The preview this vector stands for.
    var value: LinkPreview {
      LinkPreview(
        url: url, title: title, pageDescription: description,
        thumb: thumb.flatMap { Data(base64Encoded: $0) }.map { [UInt8]($0) },
        hasThumb: hasThumb)
    }
  }

  struct UrlCase: Decodable {
    let url: String
    let previewable: Bool
  }

  struct ToJsonCase: Decodable {
    let preview: Preview
    let json: String
  }

  struct DecodeCase: Decodable {
    let json: String
    let text: String
    let isWhistle: Bool
    let preview: Preview?
  }

  struct StoredCase: Decodable {
    let preview: Preview
    let stored: String
  }

  struct DecodeStoredCase: Decodable {
    let input: String?
    let preview: Preview?
  }

  struct JpegCase: Decodable {
    let bytes: String
    let looksLikeJpeg: Bool
  }

  struct BodyOfCase: Decodable {
    let text: String
    let reply: ReplyToFixtureTests.Reply?
    let preview: Preview?
    let kind: String
    let body: String
    let isOverBudget: Bool
  }

  struct SplitCase: Decodable {
    let body: String
    let isWhistle: Bool
    let text: String
    let reply: ReplyToFixtureTests.Reply?
    let preview: Preview?
  }

  struct Fixture: Decodable {
    let maxTitleCodePoints: Int
    let maxDescriptionCodePoints: Int
    let maxThumbBytes: Int
    let maxUrlLength: Int
    let previewableUrl: [UrlCase]
    let toJson: [ToJsonCase]
    let decode: [DecodeCase]
    let encodeStored: [StoredCase]
    let decodeStored: [DecodeStoredCase]
    let looksLikeJpeg: [JpegCase]
    let bodyOf: [BodyOfCase]
    let splitBody: [SplitCase]
  }

  private static func load() throws -> Fixture {
    try TransportFixture.load("link_preview_fixture.json", as: Fixture.self)
  }

  /// Whether `swift` is the preview `android` describes, each text the same bytes.
  private static func same(_ swift: LinkPreview?, _ android: Preview?) -> Bool {
    guard let swift, let android else { return swift == nil && android == nil }
    return TransportFixture.sameBytes(swift.url, android.url)
      && TransportFixture.sameBytes(swift.title, android.title)
      && TransportFixture.sameBytes(swift.pageDescription, android.description)
      && swift.thumb == android.value.thumb && swift.hasThumb == android.hasThumb
  }

  private static func same(_ swift: ReplyTo?, _ android: ReplyToFixtureTests.Reply?) -> Bool {
    guard let swift, let android else { return swift == nil && android == nil }
    return TransportFixture.sameBytes(swift.id, android.id)
      && TransportFixture.sameBytes(swift.senderId, android.from)
      && swift.kind.wire == android.kind
      && TransportFixture.sameBytes(swift.text, android.text)
  }

  @Test("the limits are the fixture's")
  func limits() throws {
    let fixture = try Self.load()
    #expect(LinkPreviewCodec.maxTitleCodePoints == fixture.maxTitleCodePoints)
    #expect(LinkPreviewCodec.maxDescriptionCodePoints == fixture.maxDescriptionCodePoints)
    #expect(LinkPreviewCodec.maxThumbBytes == fixture.maxThumbBytes)
    #expect(LinkPreviewCodec.maxURLLength == fixture.maxUrlLength)
  }

  @Test("should name the URLs a preview may as nyx-android's isPreviewableUrl")
  func previewableUrlsAsAndroid() throws {
    let fixture = try Self.load()
    #expect(fixture.previewableUrl.contains { $0.previewable })
    #expect(fixture.previewableUrl.contains { !$0.previewable })
    for expected in fixture.previewableUrl {
      #expect(
        LinkPreviewCodec.isPreviewableUrl(expected.url) == expected.previewable,
        "url: \(expected.url.prefix(60))")
    }
  }

  @Test("should write the wire object of a preview as nyx-android's toJson")
  func toJsonAsAndroid() throws {
    let fixture = try Self.load()
    #expect(fixture.toJson.count > 15)
    for expected in fixture.toJson {
      let written = LinkPreviewCodec.toJSON(expected.preview.value).serialized()
      #expect(
        TransportFixture.sameJSONText(written, expected.json),
        "toJson: \(expected.preview.title.prefix(20))")
    }
  }

  @Test("should keep and drop every preview a receiver reads as nyx-android's decode")
  func decodesAsAndroid() throws {
    let fixture = try Self.load()
    #expect(fixture.decode.count > 80)
    #expect(
      fixture.decode.contains { $0.preview != nil } && fixture.decode.contains { $0.preview == nil }
    )
    for expected in fixture.decode {
      let object = try JSONObject(parsing: expected.json)
      let decoded = LinkPreviewCodec.decode(
        object, text: expected.text, isWhistle: expected.isWhistle)
      #expect(Self.same(decoded, expected.preview), "decode: \(expected.json.prefix(120))")
    }
  }

  @Test("should write the text the database keeps as nyx-android's encodeStored")
  func encodeStoredAsAndroid() throws {
    let fixture = try Self.load()
    #expect(fixture.encodeStored.contains { $0.preview.hasThumb })
    for expected in fixture.encodeStored {
      #expect(
        TransportFixture.sameJSONText(
          LinkPreviewCodec.encodeStored(expected.preview.value), expected.stored),
        "encodeStored: \(expected.preview.title.prefix(20))")
    }
  }

  @Test("should read the text the database keeps as nyx-android's decodeStored")
  func decodeStoredAsAndroid() throws {
    let fixture = try Self.load()
    #expect(fixture.decodeStored.count > 30)
    #expect(
      fixture.decodeStored.contains { $0.preview != nil }
        && fixture.decodeStored.contains { $0.preview == nil })
    for expected in fixture.decodeStored {
      let decoded = LinkPreviewCodec.decodeStored(expected.input)
      #expect(Self.same(decoded, expected.preview), "decodeStored: \(expected.input ?? "nil")")
    }
  }

  @Test("should tell a JPEG's opening as nyx-android's looksLikeJpeg")
  func looksLikeJpegAsAndroid() throws {
    let fixture = try Self.load()
    #expect(
      fixture.looksLikeJpeg.contains { $0.looksLikeJpeg }
        && fixture.looksLikeJpeg.contains { !$0.looksLikeJpeg })
    for expected in fixture.looksLikeJpeg {
      let bytes = [UInt8](try #require(Data(base64Encoded: expected.bytes)))
      #expect(LinkPreviewCodec.looksLikeJpeg(bytes) == expected.looksLikeJpeg, "\(bytes)")
    }
  }

  @Test("should write the body of a message with a preview as nyx-android's ReplyToCodec")
  func bodyOfAsAndroid() throws {
    let fixture = try Self.load()
    #expect(fixture.bodyOf.contains { $0.preview != nil })
    for expected in fixture.bodyOf {
      let body = ReplyToCodec.bodyOf(
        expected.text, replyTo: expected.reply?.value, linkPreview: expected.preview?.value)
      #expect(TransportFixture.kind(of: body) == expected.kind, "kind: \(expected.text.prefix(40))")
      let text: String? =
        switch body {
        case .string(let text): text
        case .object(let object): object.serialized()
        default: nil
        }
      #expect(
        TransportFixture.sameJSONText(text, expected.body), "body: \(expected.text.prefix(40))")
    }
  }

  @Test("should split a body with a preview as nyx-android's ReplyToCodec")
  func splitsAsAndroid() throws {
    let fixture = try Self.load()
    #expect(fixture.splitBody.count > 25)
    #expect(
      fixture.splitBody.contains { $0.preview != nil }
        && fixture.splitBody.contains { $0.preview == nil && $0.isWhistle })
    for expected in fixture.splitBody {
      let split = ReplyToCodec.splitBody(expected.body, isWhistle: expected.isWhistle)
      let label = String(expected.body.prefix(100))
      #expect(TransportFixture.sameBytes(split.text, expected.text), "text: \(label)")
      #expect(Self.same(split.replyTo, expected.reply), "reply: \(label)")
      #expect(Self.same(split.linkPreview, expected.preview), "preview: \(label)")
    }
  }
}
