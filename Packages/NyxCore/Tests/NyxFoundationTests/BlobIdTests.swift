import Testing

@testable import NyxFoundation

/// `BlobId`. nyx-android has no test class of its own for it; `AttachmentDescriptorCodecTest`
/// holds a descriptor's `blob` to it in `should hold the blob id to 22 base64url characters
/// encoding 16 bytes`, whose ids these are.
struct BlobIdTests {
  /// The blob id of nyx-android's `AttachmentDescriptorCodecTest` and
  /// `docs/protocols/attachments.md`, "Descriptor: `navia-media/1.0/attachment`".
  static let blob = "0m2JeFP9JgrI1NtrYYWwSg"

  @Test("should take 22 base64url characters encoding 16 bytes")
  func takesBlobId() {
    #expect(BlobId.length == 22)
    #expect(BlobId.isValid(Self.blob))
    #expect(BlobId.isValid("AAAAAAAAAAAAAAAAAAAAAA"))
    #expect(BlobId.isValid("-_-_-_-_-_-_-_-_-_-_-w"))
  }

  /// Each one changed from `blob` in one way.
  static let invalid: [String] = {
    let head = String(blob.dropLast())
    let tail = String(blob.dropFirst())
    return [
      head,
      blob + "A",
      "+" + tail,
      "/" + tail,
      String(blob.dropLast(2)) + "==",
      // non-ASCII look-alikes: fullwidth A, an Arabic-Indic digit, a Cyrillic a
      "\u{FF21}" + tail,
      "\u{0663}" + tail,
      "\u{0430}" + tail,
      // the last character carries bits beyond 128
      head + "h",
      "",
    ]
  }()

  @Test("should hold the blob id to 22 base64url characters encoding 16 bytes", arguments: invalid)
  func refusesInvalidId(text: String) {
    #expect(!BlobId.isValid(text))
  }
}
