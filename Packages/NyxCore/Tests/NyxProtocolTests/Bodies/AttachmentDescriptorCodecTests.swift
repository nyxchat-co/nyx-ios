import Foundation
import NyxFixtures
import Testing

@testable import NyxProtocol

/// `AttachmentDescriptorCodec` against every rule of `docs/protocols/attachments.md`, "Descriptor:
/// `navia-media/1.0/attachment`": the port of nyx-android's `AttachmentDescriptorCodecTest`, case
/// for case, under its test names. Its four compact-size cases are in `CompactJsonSizeTests`.
struct AttachmentDescriptorCodecTests {
  static let blob = "0m2JeFP9JgrI1NtrYYWwSg"
  static let key = "IbGtcPcjVvHvyEq8xfIIUx4tg0igtWQRKUkVQk8K1Cc"
  static let digest = "0EzqLI0KSMAXuh09IQHD1nDfY5H7837mUxm8pQ0jLzc"
  static let thumb = TestJpeg.header(width: 128, height: 96)

  // MARK: - The happy path

  @Test("should parse the example descriptor of attachments md")
  func parsesTheExample() throws {
    // Given
    let body = body([imageItem(), fileItem()], text: "The second page is the one I meant.")

    // When
    let descriptor = try valid(body)

    // Then
    #expect(descriptor.text == "The second page is the one I meant.")
    #expect(descriptor.items.count == 2)

    let image = descriptor.items[0]
    #expect(image.kind == .image)
    #expect(image.mediaType == "image/jpeg")
    #expect(image.blobId == Self.blob)
    #expect(image.key == unb64(Self.key))
    #expect(image.digest == unb64(Self.digest))
    #expect(image.size == 482_113)
    #expect(image.paddedSize == 483_328)
    #expect(image.ciphertextSize == 483_528)
    #expect(image.width == 1_920)
    #expect(image.height == 1_440)
    #expect(image.thumbnail == Data(Self.thumb))
    #expect(image.filename == nil)

    let file = descriptor.items[1]
    #expect(file.kind == .file)
    #expect(file.mediaType == "application/pdf")
    #expect(file.filename == "Q3 report.pdf")
    #expect(file.size == 30_000)
    #expect(file.paddedSize == 30_720)
    #expect(file.width == nil)
    #expect(file.thumbnail == nil)
  }

  @Test("should parse voice and video items")
  func parsesVoiceAndVideo() throws {
    // When
    let descriptor = try valid(body([voiceItem(), videoItem()]))

    // Then
    let voice = descriptor.items[0]
    #expect(voice.kind == .voice)
    #expect(voice.durationMs == 7_400)
    #expect(voice.waveform == Data((0..<64).map { UInt8($0) }))
    #expect(descriptor.text == nil)

    let video = descriptor.items[1]
    #expect(video.kind == .video)
    #expect(video.durationMs == 95_000)
    #expect(video.width == 1_280)
    #expect(video.height == 720)
  }

  @Test("should ignore unknown members at every level")
  func ignoresUnknownMembers() throws {
    // Given members a later version might add, of every JSON type
    let item = imageItem()
      .with("future", ["x": [.double(1.5), .null]])
      .with("blurhash", "LEHV6nWB2yk8pyo0adR*.7kCMdnj")
    let body = body([item])
      .with("reply_to", "828bf428-6dd5-4a16-9028-812b700303b2")
      .with("ratio", .double(0.75))
      .with("flags", [true])

    // When / Then
    #expect(try valid(body).items.count == 1)
  }

  @Test("should read an explicit null for an optional member as absent")
  func readsNullAsAbsent() throws {
    // Given
    let body = body(
      [
        imageItem().with("thumb", .null),
        fileItem().with("filename", .null),
        voiceItem().with("waveform", .null),
      ],
      text: nil
    ).with("text", .null)

    // When
    let descriptor = try valid(body)

    // Then
    #expect(descriptor.text == nil)
    #expect(descriptor.items[0].thumbnail == nil)
    #expect(descriptor.items[1].filename == nil)
    #expect(descriptor.items[2].waveform == nil)
  }

  @Test("should read an empty caption as no caption")
  func readsEmptyCaptionAsNone() throws {
    #expect(try valid(body([imageItem()], text: "")).text == nil)
  }

  @Test("should keep only the members that mean something for the kind")
  func keepsOnlyMembersOfTheKind() throws {
    // Given members that belong to other kinds, some of them invalid
    let body = body([
      voiceItem().with("filename", "voice.m4a").with("thumb", "!!").with("width", -5),
      imageItem().with("waveform", "AA").with("duration_ms", 0).with("filename", "x.jpg"),
      fileItem().with("thumb", .string(b64(Self.thumb))).with("width", 99_999),
    ])

    // When
    let descriptor = try valid(body)

    // Then
    let (voice, image, file) = (descriptor.items[0], descriptor.items[1], descriptor.items[2])
    #expect(voice.filename == nil)
    #expect(voice.thumbnail == nil)
    #expect(voice.width == nil)
    #expect(image.waveform == nil)
    #expect(image.durationMs == nil)
    #expect(image.filename == nil)
    #expect(file.thumbnail == nil)
    #expect(file.width == nil)
  }

  @Test("should sanitise the filename the sender gave")
  func sanitisesTheFilename() throws {
    let descriptor = try valid(body([fileItem().with("filename", "invoice\u{202E}fdp.exe")]))

    #expect(descriptor.items.map(\.filename) == ["invoicefdp.exe"])
  }

  @Test("should keep keys, blob ids and digests out of toString")
  func keepsSecretsOutOfDescriptions() throws {
    let descriptor = try valid(
      body([fileItem().with("filename", "secret plans.pdf")], text: "private caption")
    )

    // The description, and on iOS also what reflection and `dump` print
    var dumped = ""
    dump(descriptor, to: &dumped)
    let printed =
      String(describing: descriptor) + String(describing: descriptor.items[0])
      + String(reflecting: descriptor) + dumped
    for secret in [Self.blob, Self.key, Self.digest, "secret plans", "private caption"] {
      #expect(!printed.contains(secret), "\(secret)")
    }
  }

  // MARK: - The body

  @Test("should accept a body of exactly 65 536 bytes and refuse 65 537")
  func holdsTheReceiverLimit() throws {
    // Given bodies written out in compact form, padded with an unknown member to an exact size
    let exact = try sizedBody(65_536)
    let over = try sizedBody(65_537)

    // When / Then
    let accepted = try parseArrived(exact)
    #expect(isValid(accepted), "\(accepted)")
    #expect(try parseArrived(over) == .invalid(.bodyTooLarge))
  }

  @Test(
    "should hold a body to the size it arrived at when a fraction is longer than org json keeps"
  )
  func holdsTheArrivalSizeOfALongFraction() throws {
    // Given a body that is valid but for an unknown member of `0.` and 70 000 digits, about
    // 70 KB as Navia hands it over, which the parse reads as the Double 0.0
    let text =
      #"{"v":1,"items":[\#(imageItem().compactText)],"pad":0."#
      + String(repeating: "0", count: 69_999) + "1}"
    #expect(utf8Size(text) > 65_536)
    #expect(compactSize(try JSONObject.parseStrict(text)) < 1_000, "the parse kept the digits")

    // When / Then
    #expect(try parseArrived(text) == .invalid(.bodyTooLarge))
  }

  @Test("should hold a body to the size it arrived at when its integers are beyond a long")
  func holdsTheArrivalSizeOfLongIntegers() throws {
    // Given 250 unknown members of 301-digit integers, about 77 KB as Navia hands them over; the
    // parse reads each as a Double it writes back in a few characters. Each stays within 308
    // digits, a finite Double, which an object accepts as a member.
    let text = try sizedBody(nil, members: longIntegerMembers(250))
    #expect(utf8Size(text) > 65_536)
    #expect(compactSize(try JSONObject.parseStrict(text)) < 10_000, "the parse kept the digits")

    // When / Then
    #expect(try parseArrived(text) == .invalid(.bodyTooLarge))
  }

  @Test("should accept long numbers in a body that arrived within 65 536 bytes")
  func acceptsLongNumbersWithinTheLimit() throws {
    // Given 200 unknown members of 301-digit integers and a fraction of 1 000 digits, about
    // 63 KB, padded to an exact size
    let numbers =
      longIntegerMembers(200) + #","ratio":0."# + String(repeating: "7", count: 1_000)
    let exact = try sizedBody(65_536, members: numbers)
    let over = try sizedBody(65_537, members: numbers)

    // When
    let accepted = try parseArrived(exact)

    // Then
    #expect(isValid(accepted), "\(accepted)")
    #expect(try parseArrived(over) == .invalid(.bodyTooLarge))
  }

  @Test("should refuse a body size below zero")
  func refusesANegativeBodySize() {
    for size in [-1, Int.min] {
      #expect(
        AttachmentDescriptorCodec.parse(body([imageItem()]), bodyBytes: size, captionLimit: .chat)
          == .invalid(.bodyTooLarge)
      )
    }
  }

  @Test("should refuse any version but the integer 1")
  func refusesOtherVersions() {
    let versions: [JSONValue] = [2, 0, "1", .double(1.0), true]
    for version in versions {
      expectInvalid(body([imageItem()]).with("v", version), .version, "\(version)")
    }
    expectInvalid(body([imageItem()]).without("v"), .version)
  }

  @Test("should hold items to one to ten objects")
  func holdsItemsToOneThroughTen() throws {
    expectInvalid(body([]), .items)
    expectInvalid(body(Array(repeating: imageItem(), count: 11)), .items)
    expectInvalid(body([imageItem()]).with("items", .object(imageItem())), .items)
    expectInvalid(body([imageItem()]).without("items"), .items)
    expectInvalid(
      body([imageItem()]).with("items", [.object(imageItem()), "image"]),
      .item,
      itemIndex: 1
    )

    #expect(try valid(body(Array(repeating: fileItem(), count: 10))).items.count == 10)
  }

  @Test("should drop the whole message when one item fails")
  func dropsTheWholeMessage() {
    expectInvalid(
      body([imageItem(), fileItem().with("alg", "nyx-blob-2"), voiceItem()]),
      .alg,
      itemIndex: 1
    )
  }

  // MARK: - The caption

  @Test("should hold the caption to 1 000 characters in chats and 16 000 in whistles")
  func holdsTheCaptionLimits() {
    #expect(isValid(parse(body([imageItem()], text: repeated("a", 1_000)), limit: .chat)))
    expectInvalid(body([imageItem()], text: repeated("a", 1_001)), .text)

    #expect(isValid(parse(body([imageItem()], text: repeated("a", 16_000)), limit: .whistle)))
    expectInvalid(body([imageItem()], text: repeated("a", 16_001)), .text, limit: .whistle)
  }

  @Test("should count caption characters as Unicode scalar values on receipt")
  func countsCaptionScalars() {
    // 1 000 emoji are 2 000 UTF-16 units but 1 000 characters, as the gateway counts them
    #expect(isValid(parse(body([imageItem()], text: repeated("😀", 1_000)), limit: .chat)))
    expectInvalid(body([imageItem()], text: repeated("😀", 1_001)), .text)
  }

  @Test("should refuse a caption with NUL or of the wrong type")
  func refusesABadCaption() {
    expectInvalid(body([imageItem()], text: "a\u{0}b"), .text)
    expectInvalid(body([imageItem()]).with("text", 5), .text)
    expectInvalid(body([imageItem()]).with("text", ["a"]), .text)
  }

  // MARK: - Missing members

  @Test("should refuse an item missing any required member")
  func refusesMissingRequiredMembers() {
    let required: KeyValuePairs<String, DescriptorRejection> = [
      "kind": .kind,
      "media_type": .mediaType,
      "blob": .blob,
      "alg": .alg,
      "key": .key,
      "digest": .digest,
      "size": .size,
      "padded_size": .paddedSize,
      "width": .dimensions,
      "height": .dimensions,
    ]
    for (member, reason) in required {
      expectInvalid(body([imageItem().without(member)]), reason, itemIndex: 0, "\(member)")
      expectInvalid(body([imageItem().with(member, .null)]), reason, itemIndex: 0, "\(member) null")
    }
    expectInvalid(body([videoItem().without("width")]), .dimensions, itemIndex: 0)
    expectInvalid(body([videoItem().without("duration_ms")]), .duration, itemIndex: 0)
    expectInvalid(body([voiceItem().without("duration_ms")]), .duration, itemIndex: 0)
  }

  // MARK: - Kind and media type

  @Test("should refuse an unknown kind")
  func refusesAnUnknownKind() {
    for kind in ["sticker", "IMAGE", "Image", "", "location"] {
      expectInvalid(body([imageItem().with("kind", .string(kind))]), .kind, itemIndex: 0, "\(kind)")
    }
    expectInvalid(body([imageItem().with("kind", 1)]), .kind, itemIndex: 0)
  }

  @Test("should accept only the media types each media kind allows")
  func holdsMediaKindsToTheirTypes() {
    for type in ["image/png", "image/gif", "image/webp", "image/apng"] {
      #expect(isValid(parse(body([imageItem().with("media_type", .string(type))]))), "\(type)")
    }

    let images = [
      "image/heic", "image/svg+xml", "IMAGE/JPEG", "image/jpeg; q=1",
      "text/html",
    ]
    for type in images {
      expectInvalid(
        body([imageItem().with("media_type", .string(type))]),
        .mediaType,
        itemIndex: 0,
        "\(type)"
      )
    }
    for type in ["video/quicktime", "video/webm", "audio/mp4"] {
      expectInvalid(
        body([videoItem().with("media_type", .string(type))]),
        .mediaType,
        itemIndex: 0,
        "\(type)"
      )
    }
    for type in ["audio/mpeg", "audio/ogg", "video/mp4"] {
      expectInvalid(
        body([voiceItem().with("media_type", .string(type))]),
        .mediaType,
        itemIndex: 0,
        "\(type)"
      )
    }
  }

  @Test("should accept any lowercase type and subtype for a file and nothing else")
  func holdsFileMediaTypesToRestrictedNames() {
    let accepted = [
      "application/pdf", "image/svg+xml",
      "application/vnd.openxmlformats-officedocument.wordprocessingml.document", "x-a/b",
      "a/" + repeated("b", 125),
    ]
    for type in accepted {
      #expect(isValid(parse(body([fileItem().with("media_type", .string(type))]))), "\(type)")
    }
    let refused = [
      "Application/PDF", "text/plain; charset=utf-8", "text/plain;", "application", "/pdf",
      "application/", "a/b/c", "a b/c", "a/" + repeated("b", 126), "", "аpplication/pdf", ".a/b",
      "a/-b",
    ]
    for type in refused {
      expectInvalid(
        body([fileItem().with("media_type", .string(type))]),
        .mediaType,
        itemIndex: 0,
        "\(type)"
      )
    }
  }

  // MARK: - Ids, keys and digests

  @Test("should hold the blob id to 22 base64url characters encoding 16 bytes")
  func holdsTheBlobId() {
    let blob = Self.blob
    let refused: [String] = [
      String(blob.dropLast()), blob + "A", "+" + blob.dropFirst(), "/" + blob.dropFirst(),
      String(blob.dropLast(2)) + "==",
      // non-ASCII look-alikes: fullwidth A, an Arabic-Indic digit, a Cyrillic a
      "Ａ" + blob.dropFirst(), "٣" + blob.dropFirst(), "а" + blob.dropFirst(),
      // the last character carries bits beyond 128
      String(blob.dropLast()) + "h",
    ]
    for id in refused {
      expectInvalid(body([imageItem().with("blob", .string(id))]), .blob, itemIndex: 0, "\(id)")
    }
    expectInvalid(body([imageItem().with("blob", 12_345)]), .blob, itemIndex: 0)
  }

  @Test("should hold the key and digest to 32 bytes of canonical base64url")
  func holdsTheKeyAndDigest() {
    func bad(_ value: String) -> [String] {
      [
        String(value.dropLast()),
        value + "A",
        value + "=",
        replacingCharacter(5, of: value, with: "+"),
        replacingCharacter(5, of: value, with: "é"),
        String(value.dropLast()) + "d",
        b64([UInt8](repeating: 0, count: 31)),
        b64([UInt8](repeating: 0, count: 33)),
      ]
    }
    for key in bad(Self.key) {
      expectInvalid(body([imageItem().with("key", .string(key))]), .key, itemIndex: 0, "\(key)")
    }
    for digest in bad(Self.digest) {
      expectInvalid(
        body([imageItem().with("digest", .string(digest))]),
        .digest,
        itemIndex: 0,
        "\(digest)"
      )
    }
  }

  @Test("should refuse any alg but nyx-blob-1")
  func refusesOtherAlgorithms() {
    for alg in ["nyx-blob-2", "NYX-BLOB-1", "aes-256-gcm", ""] {
      expectInvalid(body([imageItem().with("alg", .string(alg))]), .alg, itemIndex: 0, "\(alg)")
    }
  }

  // MARK: - Sizes

  @Test("should accept sizes from zero to the 100 MiB cap")
  func acceptsSizesUpToTheCap() {
    #expect(isValid(parse(body([fileItem().with("size", 0).with("padded_size", 0)]))))
    #expect(
      isValid(
        parse(body([fileItem().with("size", 104_857_600).with("padded_size", 104_857_600)]))
      )
    )
    // any padded size at or above the size is accepted, not only the ladder's own class of size
    #expect(isValid(parse(body([fileItem().with("size", 10).with("padded_size", 2_097_152)]))))
  }

  @Test("should refuse sizes the format cannot hold")
  func refusesImpossibleSizes() {
    expectInvalid(body([fileItem().with("size", -1)]), .size, itemIndex: 0)
    expectInvalid(body([fileItem().with("size", 30_721)]), .size, itemIndex: 0)
    expectInvalid(body([fileItem().with("size", "30000")]), .size, itemIndex: 0)
    expectInvalid(body([fileItem().with("size", .double(30_000.0))]), .size, itemIndex: 0)
    expectInvalid(body([fileItem().with("size", .double(1.5))]), .size, itemIndex: 0)
    expectInvalid(body([fileItem().with("size", true)]), .size, itemIndex: 0)
    expectInvalid(
      body([fileItem().with("padded_size", 104_857_601).with("size", 1)]),
      .paddedSize,
      itemIndex: 0
    )
    expectInvalid(body([fileItem().with("padded_size", -1)]), .paddedSize, itemIndex: 0)
    expectInvalid(
      body([fileItem().with("padded_size", .integer(Int64.max))]),
      .paddedSize,
      itemIndex: 0
    )
  }

  @Test("should refuse an integer too large for a long")
  func refusesAnIntegerBeyondInt64() throws {
    let text = body([fileItem()]).compactText
      .replacingOccurrences(of: #""size":30000"#, with: #""size":100000000000000000000"#)

    #expect(try parseArrived(text) == .invalid(.size, itemIndex: 0))
  }

  @Test("should hold width and height to 1 through 16 384")
  func holdsDimensions() {
    #expect(isValid(parse(body([imageItem().with("width", 16_384).with("height", 1)]))))
    let refused: [JSONValue] = [0, -1, 16_385, .double(1.5)]
    for value in refused {
      expectInvalid(body([imageItem().with("width", value)]), .dimensions, itemIndex: 0, "\(value)")
      expectInvalid(
        body([videoItem().with("height", value)]),
        .dimensions,
        itemIndex: 0,
        "\(value)"
      )
    }
  }

  @Test("should hold durations to 30 minutes for voice and three hours for video")
  func holdsDurations() {
    #expect(isValid(parse(body([voiceItem().with("duration_ms", 1_800_000)]))))
    #expect(isValid(parse(body([videoItem().with("duration_ms", 10_800_000)]))))

    expectInvalid(body([voiceItem().with("duration_ms", 1_800_001)]), .duration, itemIndex: 0)
    expectInvalid(body([voiceItem().with("duration_ms", 0)]), .duration, itemIndex: 0)
    expectInvalid(body([videoItem().with("duration_ms", 10_800_001)]), .duration, itemIndex: 0)
    expectInvalid(body([videoItem().with("duration_ms", "95000")]), .duration, itemIndex: 0)
  }

  // MARK: - Thumbnails and waveforms

  @Test("should accept a baseline JPEG thumbnail of up to 2 048 bytes and 128 px")
  func acceptsTheLargestThumbnail() throws {
    let largest = try jpegOfSize(2_048, width: 128, height: 128)

    let descriptor = try valid(
      body([
        imageItem().with("thumb", .string(b64(largest))),
        videoItem().with("thumb", .string(b64(Self.thumb))),
      ])
    )

    #expect(descriptor.items[0].thumbnail == Data(largest))
    #expect(descriptor.items[1].thumbnail == Data(Self.thumb))
  }

  @Test("should refuse an oversize or malformed thumbnail")
  func refusesBadThumbnails() throws {
    let cases: KeyValuePairs<String, String> = [
      "2 049 bytes": b64(try jpegOfSize(2_049, width: 64, height: 64)),
      "129 px wide": b64(TestJpeg.header(width: 129, height: 10)),
      "129 px high": b64(TestJpeg.header(width: 10, height: 129)),
      "zero height": b64(TestJpeg.header(width: 10, height: 0)),
      "progressive": b64(TestJpeg.header(width: 64, height: 64, sofMarker: 0xC2)),
      "no frame": b64(TestJpeg.header(width: 64, height: 64, withFrame: false)),
      "PNG": b64([0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]),
      "empty": "",
      "not base64url": "/9j/4AAQ",
      "padded": b64(Self.thumb) + "=",
    ]
    for (name, thumb) in cases {
      expectInvalid(
        body([imageItem().with("thumb", .string(thumb))]),
        .thumbnail,
        itemIndex: 0,
        "\(name)"
      )
    }
    expectInvalid(body([imageItem().with("thumb", 7)]), .thumbnail, itemIndex: 0)
  }

  @Test("should hold a waveform to 1 through 100 bytes")
  func holdsTheWaveform() {
    #expect(isValid(parse(body([voiceItem().with("waveform", .string(b64([0])))]))))
    let hundred = [UInt8](repeating: 0, count: 100)
    #expect(isValid(parse(body([voiceItem().with("waveform", .string(b64(hundred)))]))))

    expectInvalid(body([voiceItem().with("waveform", "")]), .waveform, itemIndex: 0)
    let tooLong = [UInt8](repeating: 0, count: 101)
    expectInvalid(
      body([voiceItem().with("waveform", .string(b64(tooLong)))]),
      .waveform,
      itemIndex: 0
    )
    expectInvalid(body([voiceItem().with("waveform", "AA=")]), .waveform, itemIndex: 0)
  }

  @Test("should refuse a filename that is not a string")
  func refusesANonStringFilename() {
    expectInvalid(body([fileItem().with("filename", 42)]), .filename, itemIndex: 0)
  }

  // MARK: - REFUSED items

  @Test("should refuse items of a kind this receiver does not take")
  func refusesKindsTheReceiverDoesNotTake() throws {
    let descriptor = try valid(body([imageItem(), videoItem()]))

    #expect(
      !AttachmentDescriptorCodec.isRefused(
        descriptor.items[0],
        receivable: [.image],
        fromOrganisationToSource: false
      )
    )
    #expect(
      AttachmentDescriptorCodec.isRefused(
        descriptor.items[1],
        receivable: [.image],
        fromOrganisationToSource: false
      )
    )
  }

  @Test(
    "should refuse an organisation item to a source unless it is an image of the fixed size class"
  )
  func refusesOrganisationItemsOutsideTheSizeClass() throws {
    let fixed = try single(
      valid(body([imageItem().with("size", 1_500_000).with("padded_size", 2_097_152)]))
    )
    let otherSize = try single(valid(body([imageItem()])))
    let file = try single(
      valid(body([fileItem().with("size", 1).with("padded_size", 2_097_152)]))
    )
    let all = Set(AttachmentKind.allCases)

    #expect(
      !AttachmentDescriptorCodec.isRefused(fixed, receivable: all, fromOrganisationToSource: true))
    #expect(
      AttachmentDescriptorCodec.isRefused(
        otherSize, receivable: all, fromOrganisationToSource: true))
    #expect(
      AttachmentDescriptorCodec.isRefused(file, receivable: all, fromOrganisationToSource: true))
    #expect(
      !AttachmentDescriptorCodec.isRefused(
        otherSize, receivable: all, fromOrganisationToSource: false)
    )
  }
}
