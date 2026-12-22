import Testing

@testable import NyxProtocol

/// The values of an organisation's capabilities as nyx-android's domain has them: `PeerFeatures`,
/// `AttachmentCapabilities`, `AttachmentKind` and `FeaturesLimits`
/// (`docs/protocols/attachments.md`). Their body rules are `PeerFeaturesCodecTests`'.
struct PeerFeaturesTests {
  private let capabilities = AttachmentCapabilities(
    send: [.image, .file], receive: [.image, .voice], maxBytes: 1_048_576)

  @Test("should name the attachments capability as Android does")
  func names() {
    #expect(PeerFeatures.attachments1 == "attachments/1")
  }

  @Test("should take a value with attachments/1 and attachments, and one with neither")
  func takesAPair() {
    let withAttachments = PeerFeatures(
      features: ["calls/1", PeerFeatures.attachments1], attachments: capabilities)
    let without = PeerFeatures(features: ["calls/1"])
    let empty = PeerFeatures(features: [])

    #expect(withAttachments.supportsAttachments)
    #expect(withAttachments.attachments == capabilities)
    #expect(!without.supportsAttachments)
    #expect(without.attachments == nil)
    #expect(empty.features.isEmpty)
  }

  @Test("should be equal, and hash equal, for the same names in any order, as two Kotlin sets are")
  func setEquality() {
    let one = PeerFeatures(
      features: [PeerFeatures.attachments1, "calls/1"], attachments: capabilities)
    let other = PeerFeatures(
      features: ["calls/1", PeerFeatures.attachments1, "calls/1"], attachments: capabilities)
    let otherCapabilities = PeerFeatures(
      features: [PeerFeatures.attachments1, "calls/1"],
      attachments: AttachmentCapabilities(send: [], receive: [], maxBytes: 0))

    #expect(one == other)
    #expect(one.hashValue == other.hashValue)
    #expect(Set([one, other]).count == 1)
    #expect(one != otherCapabilities)
    #expect(one != PeerFeatures(features: [PeerFeatures.attachments1], attachments: capabilities))
  }

  @Test("should order the kinds as Kotlin declares them")
  func kindOrder() {
    #expect(AttachmentKind.allCases.sorted() == [.image, .video, .voice, .file])
    #expect(
      [AttachmentKind.file, .image, .voice, .video].sorted() == [.image, .video, .voice, .file])
    #expect(AttachmentKind.image < .video)
    #expect(!(AttachmentKind.file < .file))
  }

  @Test(
    "should keep the Kotlin names as raw values, as nyx-android stores them, apart from the wire")
  func kindNames() {
    #expect(AttachmentKind.allCases.map(\.rawValue) == ["IMAGE", "VIDEO", "VOICE", "FILE"])
    #expect(AttachmentKind(rawValue: "image") == nil)
    #expect(AttachmentKind.allCases.map(\.wireName) == ["image", "video", "voice", "file"])
    #expect(AttachmentKind(wireName: "IMAGE") == nil)
  }

  @Test("should keep the limits of the features exchange as Android does")
  func limits() {
    #expect(FeaturesLimits.maxNames == 32)
    #expect(FeaturesLimits.maxNameLength == 32)
    #expect(FeaturesLimits.maxPaddedSize == 104_857_600)
  }
}
