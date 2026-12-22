import Foundation
import Testing

@testable import NyxProtocol

/// The reply codec and `JsonText` against `reply_to_fixture.json`, what nyx-android's own
/// `ReplyToCodec` and `JsonText` (compiled by `scripts/fixtures/transport/generate.sh`, on
/// Android's org.json) answered for each input. Text is compared by its UTF-8 bytes, never with
/// `String` equality, which takes canonically equivalent text for the same.
struct ReplyToFixtureTests {
  struct Reply: Decodable {
    let id: String
    let from: String
    let kind: String
    let text: String?

    /// The `ReplyTo` this vector stands for.
    var value: ReplyTo {
      ReplyTo(id: id, senderId: from, kind: ReplyKind.fromWire(kind), text: text)
    }
  }

  struct EncodeCase: Decodable {
    let reply: Reply
    let encoded: String
  }

  struct DecodeCase: Decodable {
    let input: String?
    let reply: Reply?
  }

  struct BodyOfCase: Decodable {
    let text: String
    let reply: Reply?
    let kind: String
    let body: String
  }

  struct SplitCase: Decodable {
    let body: String
    let text: String
    let reply: Reply?
  }

  struct SnippetCase: Decodable {
    let text: String
    let snippet: String
  }

  struct KindCase: Decodable {
    let wire: String
    let kind: String
  }

  struct JsonTextCase: Decodable {
    let text: String
    let exceedsDepth: Bool
    let isStrictBounded: Bool
  }

  struct Fixture: Decodable {
    let maxSnippetCodePoints: Int
    let maxDidBytes: Int
    let encode: [EncodeCase]
    let decode: [DecodeCase]
    let bodyOf: [BodyOfCase]
    let splitBody: [SplitCase]
    let snippetOf: [SnippetCase]
    let kinds: [KindCase]
    let jsonText: [JsonTextCase]
  }

  private static func load() throws -> Fixture {
    try TransportFixture.load("reply_to_fixture.json", as: Fixture.self)
  }

  /// Whether `swift` is the reply `android` describes, each text the same bytes.
  private static func same(_ swift: ReplyTo?, _ android: Reply?) -> Bool {
    guard let swift, let android else { return swift == nil && android == nil }
    return TransportFixture.sameBytes(swift.id, android.id)
      && TransportFixture.sameBytes(swift.senderId, android.from)
      && swift.kind.wire == android.kind
      && TransportFixture.sameBytes(swift.text, android.text)
  }

  @Test("the limits are the fixture's")
  func limits() throws {
    let fixture = try Self.load()
    #expect(ReplyToCodec.maxSnippetCodePoints == fixture.maxSnippetCodePoints)
    #expect(ReplyToCodec.maxDIDBytes == fixture.maxDidBytes)
  }

  @Test(
    "should encode a quote as nyx-android's ReplyToCodec: a reply to text, to an attachment, cut and unicode"
  )
  func encodesAsAndroid() throws {
    let fixture = try Self.load()
    #expect(fixture.encode.count > 20)
    for expected in fixture.encode {
      #expect(
        TransportFixture.sameJSONText(
          ReplyToCodec.encode(expected.reply.value), expected.encoded),
        "encode: \(expected.encoded)")
    }
  }

  @Test("should decode and reject every input as nyx-android's ReplyToCodec")
  func decodesAsAndroid() throws {
    let fixture = try Self.load()
    #expect(fixture.decode.count > 100)
    #expect(
      fixture.decode.contains { $0.reply != nil } && fixture.decode.contains { $0.reply == nil })
    for expected in fixture.decode {
      let decoded = ReplyToCodec.decode(expected.input)
      #expect(Self.same(decoded, expected.reply), "decode: \(expected.input ?? "nil")")
    }
  }

  @Test("should write the body of a plain message and of a reply as nyx-android's ReplyToCodec")
  func bodyOfAsAndroid() throws {
    let fixture = try Self.load()
    #expect(
      fixture.bodyOf.contains { $0.kind == "string" }
        && fixture.bodyOf.contains { $0.kind == "object" })
    for expected in fixture.bodyOf {
      let body = ReplyToCodec.bodyOf(expected.text, replyTo: expected.reply?.value)
      #expect(TransportFixture.kind(of: body) == expected.kind, "kind: \(expected.text)")
      let text: String? =
        switch body {
        case .string(let text): text
        case .object(let object): object.serialized()
        default: nil
        }
      #expect(TransportFixture.sameJSONText(text, expected.body), "body: \(expected.text)")
    }
  }

  @Test(
    "should split every body as nyx-android's ReplyToCodec: verbatim unless a whole reply object")
  func splitsAsAndroid() throws {
    let fixture = try Self.load()
    #expect(fixture.splitBody.count > 60)
    #expect(
      fixture.splitBody.contains { $0.reply != nil }
        && fixture.splitBody.contains { $0.reply == nil })
    for expected in fixture.splitBody {
      let split = ReplyToCodec.splitBody(expected.body)
      let label = String(expected.body.prefix(80))
      #expect(TransportFixture.sameBytes(split.text, expected.text), "text: \(label)")
      #expect(Self.same(split.replyTo, expected.reply), "reply: \(label)")
    }
  }

  @Test("should cut a snippet where nyx-android's ReplyToCodec cuts it")
  func snippetsAsAndroid() throws {
    let fixture = try Self.load()
    #expect(fixture.snippetOf.contains { $0.snippet.utf8.count < $0.text.utf8.count })
    for expected in fixture.snippetOf {
      #expect(
        TransportFixture.sameBytes(ReplyToCodec.snippetOf(expected.text), expected.snippet),
        "snippet of \(expected.text.unicodeScalars.count) code points")
    }
  }

  @Test("should read a kind's word as nyx-android's ReplyKind.fromWire")
  func kindsAsAndroid() throws {
    let fixture = try Self.load()
    #expect(!fixture.kinds.isEmpty)
    for expected in fixture.kinds {
      #expect(ReplyKind.fromWire(expected.wire).wire == expected.kind, "kind: \(expected.wire)")
    }
  }

  @Test("should bound and vet JSON text as nyx-android's JsonText")
  func jsonTextAsAndroid() throws {
    let fixture = try Self.load()
    #expect(fixture.jsonText.count > 100)
    #expect(
      fixture.jsonText.contains { $0.isStrictBounded }
        && fixture.jsonText.contains { !$0.isStrictBounded })
    #expect(fixture.jsonText.contains { $0.exceedsDepth })
    for expected in fixture.jsonText {
      let label = String(expected.text.prefix(80))
      #expect(JsonText.exceedsDepth(expected.text) == expected.exceedsDepth, "depth: \(label)")
      #expect(
        JsonText.isStrictBounded(expected.text) == expected.isStrictBounded, "strict: \(label)")
    }
  }
}
