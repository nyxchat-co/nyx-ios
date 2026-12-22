import Foundation
import NyxFixtures
import Testing

@testable import NyxProtocol

/// The tests of `AttachmentDescriptorCodecTests` on building; fixture; view_once and timer; helpers.
extension AttachmentDescriptorCodecTests {
  // MARK: - Building

  @Test("should build a body that parses back to the same items")
  func buildsABodyThatParsesBack() throws {
    // Given
    let items = try valid(body([imageItem(), fileItem(), voiceItem(), videoItem()])).items

    // When
    let built = try builtBody(
      AttachmentDescriptorCodec.build(text: "caption", items: items, captionLimit: .chat)
    )

    // Then
    #expect(built["v"] == 1)
    let reparsed = try valid(built)
    #expect(reparsed.text == "caption")
    #expect(reparsed.items.count == items.count)
    for (after, before) in zip(reparsed.items, items) {
      #expect(after.kind == before.kind)
      #expect(after.mediaType == before.mediaType)
      #expect(after.blobId == before.blobId)
      #expect(after.key == before.key)
      #expect(after.digest == before.digest)
      #expect(after.size == before.size)
      #expect(after.paddedSize == before.paddedSize)
      #expect(after.width == before.width)
      #expect(after.height == before.height)
      #expect(after.durationMs == before.durationMs)
      #expect(after.thumbnail == before.thumbnail)
      #expect(after.waveform == before.waveform)
      #expect(after.filename == before.filename)
    }
    #expect(builtItems(built).first?["alg"] == "nyx-blob-1")
  }

  @Test("should sanitise the filename and strip NUL from the caption before sending")
  func sanitisesBeforeSending() throws {
    var item = try single(valid(body([fileItem()])))
    item.filename = "../\u{202E}evil\u{0}.pdf"

    let built = try builtBody(
      AttachmentDescriptorCodec.build(text: "a\u{0}b", items: [item], captionLimit: .chat)
    )

    #expect(built["text"] == "ab")
    #expect(builtItems(built).first?["filename"] == "_evil.pdf")
  }

  @Test("should leave thumbnails out when told to")
  func leavesThumbnailsOut() throws {
    let items = try valid(body([imageItem(), videoItem()])).items

    let built = try builtBody(
      AttachmentDescriptorCodec.build(
        text: nil,
        items: items,
        captionLimit: .chat,
        includeThumbnails: false
      )
    )

    #expect(!built.has("text"))
    for item in builtItems(built) { #expect(!item.has("thumb")) }
  }

  @Test("should drop thumbnails last item first until the body fits 24 576 bytes")
  func dropsThumbnailsLastItemFirst() throws {
    // Given ten images with the largest thumbnails, about 2.7 KiB each in base64url
    let thumb = try jpegOfSize(2_048, width: 128, height: 128)
    let items = try valid(
      body(Array(repeating: imageItem().with("thumb", .string(b64(thumb))), count: 10))
    ).items

    // When
    let built = try builtBody(
      AttachmentDescriptorCodec.build(text: nil, items: items, captionLimit: .chat))

    // Then the first items keep theirs and the last lose theirs
    let kept = builtItems(built).map { $0.has("thumb") }
    let firstDropped = try #require(kept.firstIndex(of: false))
    #expect((1...9).contains(firstDropped))
    #expect(kept[..<firstDropped].allSatisfy { $0 })
    #expect(kept[firstDropped...].allSatisfy { !$0 })
    #expect(compactSize(built) <= 24_576)
    // and keeping one more would have gone over
    var oneMoreItems = builtItems(built)
    oneMoreItems[firstDropped]["thumb"] = .string(b64(thumb))
    let oneMore = built.with("items", .array(JSONArray(oneMoreItems.map(JSONValue.object))))
    #expect(compactSize(oneMore) > 24_576)
  }

  @Test("should report a body that stays too large without thumbnails")
  func reportsABodyThatStaysTooLarge() throws {
    // Given a whistle caption of 16 000 three-byte characters, 48 000 bytes on its own
    let items = try valid(body([imageItem()])).items

    // When
    let result = try AttachmentDescriptorCodec.build(
      text: repeated("€", 16_000),
      items: items,
      captionLimit: .whistle
    )

    // Then
    #expect(result == .tooLarge)
  }

  @Test("should refuse to build what receivers would drop")
  func refusesToBuildWhatReceiversDrop() throws {
    let image = try single(valid(body([imageItem()])))
    var webp = image
    webp.mediaType = "image/heic"

    #expect(throws: DescriptorBuildError.itemCount) {
      try AttachmentDescriptorCodec.build(text: nil, items: [], captionLimit: .chat)
    }
    #expect(throws: DescriptorBuildError.itemCount) {
      try AttachmentDescriptorCodec.build(
        text: nil,
        items: Array(repeating: image, count: 11),
        captionLimit: .chat
      )
    }
    #expect(throws: DescriptorBuildError.captionTooLong) {
      try AttachmentDescriptorCodec.build(
        text: repeated("a", 1_001), items: [image], captionLimit: .chat)
    }
    // composers count UTF-16 units, which is stricter than the receiver's count
    #expect(throws: DescriptorBuildError.captionTooLong) {
      try AttachmentDescriptorCodec.build(
        text: repeated("😀", 501), items: [image], captionLimit: .chat)
    }
    #expect(throws: DescriptorBuildError.item(index: 0, reason: .mediaType)) {
      try AttachmentDescriptorCodec.build(text: nil, items: [webp], captionLimit: .chat)
    }
  }

  // MARK: - Fixture

  @Test("reads the example descriptor fixture and builds it back to the same bytes")
  func roundTripsTheExampleFixture() throws {
    let text = try fixtureText("body_attachment_example.json")
    let parsed = try parseArrived(text)
    guard case .valid(let descriptor) = parsed else {
      Issue.record("expected a valid descriptor, got \(parsed)")
      return
    }

    let built = try builtBody(
      AttachmentDescriptorCodec.build(
        text: descriptor.text, items: descriptor.items, captionLimit: .chat)
    )

    #expect(built.compactText == text)
    #expect(
      try JSONObject.parseStrict(text)
        == body([imageItem(), fileItem()], text: "The second page is the one I meant."))
  }

  // MARK: - view_once and timer

  @Test("should read view_once as the fixture says, by thread kind")
  func readsViewOnceAsTheFixtureSays() throws {
    var read = 0
    for entry in try ControlFramesFixture.entries("view_once") {
      let name = entry.optString("name")
      let body = try #require(entry.optJSONObject("body"), "\(name)")
      let limit: CaptionLimit = entry.optString("thread") == "whistle" ? .whistle : .chat
      let result = parse(body, limit: limit)

      guard case .bool(let isValid)? = entry.opt("valid") else { throw StopTest() }
      guard isValid else {
        #expect(!self.isValid(result), "\(name)")
        read += 1
        continue
      }
      guard case .valid(let descriptor) = result else {
        Issue.record("\(name): expected a valid descriptor, got \(result)")
        continue
      }
      guard case .bool(let viewOnce)? = entry.opt("view_once"),
        case .bool(let thumbKept)? = entry.opt("thumb_kept")
      else { throw StopTest() }
      #expect(descriptor.viewOnce == viewOnce, "\(name)")
      #expect((descriptor.items[0].thumbnail != nil) == thumbKept, "\(name)")
      read += 1
    }

    #expect(read == 12)
  }

  @Test("should drop a view_once that is not a boolean or not one image or video without a caption")
  func dropsAMalformedViewOnce() throws {
    let once = JSONValue.bool(true)

    expectInvalid(body([imageItem()]).with("view_once", 1), .viewOnce)
    expectInvalid(body([imageItem()]).with("view_once", "true"), .viewOnce)
    expectInvalid(body([imageItem(), imageItem()]).with("view_once", once), .viewOnce)
    expectInvalid(body([imageItem()], text: "caption").with("view_once", once), .viewOnce)
    expectInvalid(body([fileItem()]).with("view_once", once), .viewOnce)
    expectInvalid(body([voiceItem()]).with("view_once", once), .viewOnce)
    expectInvalid(body([imageItem()]).with("view_once", once), .viewOnce, limit: .whistle)
    // an empty caption is no caption
    #expect(try valid(body([imageItem()], text: "").with("view_once", once)).viewOnce)
    // an explicit false is a normal message in either thread kind
    #expect(try !valid(body([imageItem()]).with("view_once", false), limit: .whistle).viewOnce)
  }

  @Test("should discard the thumbnail of a view-once item unread")
  func discardsTheThumbnailOfAViewOnceItem() throws {
    // a thumbnail that would fail the item rules is not read at all
    let broken = imageItem().with("thumb", .string("not a jpeg"))
    #expect(try valid(body([broken]).with("view_once", true)).items[0].thumbnail == nil)
    expectInvalid(body([broken]), .thumbnail, itemIndex: 0)

    let kept = try valid(body([imageItem()]).with("view_once", true)).items[0]
    #expect(kept.thumbnail == nil)
    #expect(try valid(body([imageItem()])).items[0].thumbnail == Data(Self.thumb))
  }

  @Test("should read the timer of a descriptor as a chat message's and ignore it in a whistle")
  func readsTheTimerOfADescriptor() throws {
    let timer = JSONValue.object(JSONObject(["secs": 86_400, "rev": 3]))

    #expect(
      try valid(body([imageItem()]).with("timer", timer)).timer == ChatTimer(secs: 86_400, rev: 3))
    #expect(try valid(body([imageItem()])).timer == nil)
    #expect(try valid(body([imageItem()]).with("timer", timer), limit: .whistle).timer == nil)
    // a timer never fails the descriptor: it is clamped, or absent when it cannot be read
    let short = JSONValue.object(JSONObject(["secs": 5, "rev": 2]))
    #expect(
      try valid(body([imageItem()]).with("timer", short)).timer
        == ChatTimer(secs: ChatTimerCodec.minSecs, rev: 2))
    let unreadable = JSONValue.object(JSONObject(["secs": "60", "rev": 1]))
    #expect(try valid(body([imageItem()]).with("timer", unreadable)).timer == nil)
    #expect(try valid(body([imageItem()]).with("timer", 7)).timer == nil)
    // and it travels with a view-once message
    let both = try valid(body([imageItem()]).with("view_once", true).with("timer", timer))
    #expect(both.viewOnce)
    #expect(both.timer == ChatTimer(secs: 86_400, rev: 3))
  }

  @Test("should write the timer, then view_once, and read them back")
  func buildsATimerAndViewOnce() throws {
    let items = try valid(body([imageItem()])).items
    let timer = ChatTimer(secs: 3_600, rev: 4)

    let built = try builtBody(
      AttachmentDescriptorCodec.build(
        text: nil, items: items, captionLimit: .chat, timer: timer, viewOnce: true))

    // the members come in this order, after the items
    let keys = built.keys
    #expect(keys.suffix(2) == ["timer", "view_once"])
    #expect(built["view_once"] == true)
    let reparsed = try valid(built)
    #expect(reparsed.viewOnce)
    #expect(reparsed.timer == timer)
  }

  @Test("should write no timer and no view_once when there are none")
  func buildsNeitherByDefault() throws {
    let items = try valid(body([imageItem()])).items

    let built = try builtBody(
      AttachmentDescriptorCodec.build(text: "caption", items: items, captionLimit: .chat))

    #expect(!built.has("timer"))
    #expect(!built.has("view_once"))
  }

  @Test("should leave the thumbnail of a view-once item out")
  func viewOnceHasNoThumbnail() throws {
    let items = try valid(body([imageItem()])).items
    #expect(items[0].thumbnail != nil)

    let built = try builtBody(
      AttachmentDescriptorCodec.build(
        text: nil, items: items, captionLimit: .chat, viewOnce: true))

    for item in builtItems(built) { #expect(!item.has("thumb")) }
  }

  @Test("should refuse a view-once body a receiver would drop")
  func refusesAMalformedViewOnce() throws {
    let image = try single(valid(body([imageItem()])))
    let file = try single(valid(body([fileItem()])))
    let voice = try single(valid(body([voiceItem()])))

    #expect(throws: DescriptorBuildError.viewOnce) {
      try AttachmentDescriptorCodec.build(
        text: "caption", items: [image], captionLimit: .chat, viewOnce: true)
    }
    #expect(throws: DescriptorBuildError.viewOnce) {
      try AttachmentDescriptorCodec.build(
        text: nil, items: [image, image], captionLimit: .chat, viewOnce: true)
    }
    #expect(throws: DescriptorBuildError.viewOnce) {
      try AttachmentDescriptorCodec.build(
        text: nil, items: [file], captionLimit: .chat, viewOnce: true)
    }
    #expect(throws: DescriptorBuildError.viewOnce) {
      try AttachmentDescriptorCodec.build(
        text: nil, items: [voice], captionLimit: .chat, viewOnce: true)
    }
    // an empty caption is no caption
    _ = try AttachmentDescriptorCodec.build(
      text: "", items: [image], captionLimit: .chat, viewOnce: true)
  }

  // MARK: - Helpers

  /// The codec's parse of `body` with the size Navia would report for it: its compact text as
  /// UTF-8. Every member of these bodies is one the compact text writes back as it was built.
  func parse(_ body: JSONObject, limit: CaptionLimit = .chat) -> DescriptorParseResult {
    AttachmentDescriptorCodec.parse(body, bodyBytes: compactSize(body), captionLimit: limit)
  }

  /// The codec's parse of `text` as the FFI hands it over: parsed, and measured as it arrived.
  func parseArrived(_ text: String, limit: CaptionLimit = .chat) throws
    -> DescriptorParseResult
  {
    AttachmentDescriptorCodec.parse(
      try JSONObject.parseStrict(text),
      bodyBytes: utf8Size(text),
      captionLimit: limit
    )
  }

  func isValid(_ result: DescriptorParseResult) -> Bool {
    if case .valid = result { true } else { false }
  }

  func valid(
    _ body: JSONObject,
    limit: CaptionLimit = .chat,
    sourceLocation: SourceLocation = #_sourceLocation
  ) throws -> AttachmentDescriptor {
    let result = parse(body, limit: limit)
    guard case .valid(let descriptor) = result else {
      Issue.record("expected a valid descriptor, got \(result)", sourceLocation: sourceLocation)
      throw StopTest()
    }
    return descriptor
  }

  func single(_ descriptor: AttachmentDescriptor) throws -> AttachmentDescriptorItem {
    try #require(descriptor.items.count == 1)
    return descriptor.items[0]
  }

  func builtBody(
    _ result: DescriptorBuildResult,
    sourceLocation: SourceLocation = #_sourceLocation
  ) throws -> JSONObject {
    guard case .built(let body) = result else {
      Issue.record("expected a built descriptor, got \(result)", sourceLocation: sourceLocation)
      throw StopTest()
    }
    return body
  }

  func builtItems(_ body: JSONObject) -> [JSONObject] {
    (body["items"]?.arrayValue ?? []).compactMap { $0?.objectValue }
  }

  func expectInvalid(
    _ body: JSONObject,
    _ reason: DescriptorRejection,
    itemIndex: Int? = nil,
    limit: CaptionLimit = .chat,
    _ comment: Comment? = nil,
    sourceLocation: SourceLocation = #_sourceLocation
  ) {
    #expect(
      parse(body, limit: limit) == .invalid(reason, itemIndex: itemIndex),
      comment,
      sourceLocation: sourceLocation
    )
  }

  func body(_ items: [JSONObject], text: String? = nil) -> JSONObject {
    var body = JSONObject(["v": 1])
    if let text { body["text"] = .string(text) }
    body["items"] = .array(JSONArray(items.map(JSONValue.object)))
    return body
  }

  func imageItem() -> JSONObject {
    JSONObject([
      "kind": "image",
      "media_type": "image/jpeg",
      "blob": .string(Self.blob),
      "alg": "nyx-blob-1",
      "key": .string(Self.key),
      "digest": .string(Self.digest),
      "size": 482_113,
      "padded_size": 483_328,
      "width": 1_920,
      "height": 1_440,
      "thumb": .string(b64(Self.thumb)),
    ])
  }

  func fileItem() -> JSONObject {
    JSONObject([
      "kind": "file",
      "media_type": "application/pdf",
      "filename": "Q3 report.pdf",
      "blob": "iy7Z1u_E9jHEhjwiMU7tpg",
      "alg": "nyx-blob-1",
      "key": "eE32g8w87jw06pmft45JT61b-NaNkssqsFg0fl56Mdc",
      "digest": "vliIjxcud2JJAaIEwZgq-SwF3GKgXbMoOl8RdOZaros",
      "size": 30_000,
      "padded_size": 30_720,
    ])
  }

  func voiceItem() -> JSONObject {
    JSONObject([
      "kind": "voice",
      "media_type": "audio/mp4",
      "blob": .string(Self.blob),
      "alg": "nyx-blob-1",
      "key": .string(Self.key),
      "digest": .string(Self.digest),
      "size": 29_600,
      "padded_size": 30_720,
      "duration_ms": 7_400,
      "waveform": .string(b64((0..<64).map { UInt8($0) })),
    ])
  }

  func videoItem() -> JSONObject {
    JSONObject([
      "kind": "video",
      "media_type": "video/mp4",
      "blob": .string(Self.blob),
      "alg": "nyx-blob-1",
      "key": .string(Self.key),
      "digest": .string(Self.digest),
      "size": 9_000_000,
      "padded_size": 9_175_040,
      "width": 1_280,
      "height": 720,
      "duration_ms": 95_000,
    ])
  }

  /// A compact body text: one image item, then `members` as written, then an unknown string
  /// member that pads the text to exactly `bytes` bytes. A nil `bytes` leaves the padding out.
  func sizedBody(
    _ bytes: Int?,
    members: String = "",
    sourceLocation: SourceLocation = #_sourceLocation
  ) throws -> String {
    let base = #"{"v":1,"items":[\#(imageItem().compactText)]\#(members)}"#
    guard let bytes else { return base }
    // `,"pad":""` adds nine bytes around the padding
    let pad = bytes - utf8Size(base) - 9
    let text = String(base.dropLast()) + #","pad":""# + repeated("x", pad) + #""}"#
    try #require(utf8Size(text) == bytes, sourceLocation: sourceLocation)
    return text
  }

  /// `count` unknown members, each a 301-digit integer, as compact text with a leading comma.
  func longIntegerMembers(_ count: Int) -> String {
    (0..<count).map { #","n\#($0)":"# + repeated("9", 301) }.joined()
  }

  func jpegOfSize(_ bytes: Int, width: Int, height: Int) throws -> [UInt8] {
    let bare = TestJpeg.header(width: width, height: height).count
    // a comment segment adds four bytes of marker and length around its payload
    let jpeg = TestJpeg.header(width: width, height: height, padding: bytes - bare - 4)
    try #require(jpeg.count == bytes)
    return jpeg
  }

  func repeated(_ text: String, _ count: Int) -> String {
    String(repeating: text, count: count)
  }

  /// `value.replaceRange(index, index + 1, replacement)` on an ASCII `value`.
  func replacingCharacter(_ index: Int, of value: String, with replacement: String)
    -> String
  {
    String(value.prefix(index)) + replacement + value.dropFirst(index + 1)
  }
}
