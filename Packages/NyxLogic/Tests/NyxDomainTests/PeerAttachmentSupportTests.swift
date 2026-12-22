import NyxProtocol
import Testing

@testable import NyxDomain

/// `PeerAttachmentSupport.accepts` (`docs/protocols/attachments.md`, "Capabilities: `features`"):
/// the kinds and the size a peer accepts. `PeerFeatures` itself is NyxProtocol's
/// (`PeerFeaturesTests` there).
struct PeerAttachmentSupportTests {
  @Test("should accept a kind the peer receives up to its max_bytes, and nothing past it")
  func acceptsUpToMaxBytes() {
    let support = PeerAttachmentSupport.supported(receive: [.image], maxBytes: 1_000)

    #expect(support.accepts(.image, paddedSize: 0))
    #expect(support.accepts(.image, paddedSize: 1_000))
    #expect(!support.accepts(.image, paddedSize: 1_001))
    #expect(!support.accepts(.image, paddedSize: -1))
    #expect(!support.accepts(.file, paddedSize: 10))
  }

  @Test("should hold a max_bytes above the largest padded size to that size")
  func capsMaxBytes() {
    let support = PeerAttachmentSupport.supported(receive: [.file], maxBytes: Int64.max)

    #expect(support.accepts(.file, paddedSize: FeaturesLimits.maxPaddedSize))
    #expect(!support.accepts(.file, paddedSize: FeaturesLimits.maxPaddedSize + 1))
    #expect(FeaturesLimits.maxPaddedSize == 104_857_600)
  }

  @Test("should accept nothing under a negative max_bytes, where Kotlin's range is empty")
  func negativeMaxBytes() {
    let support = PeerAttachmentSupport.supported(receive: [.file], maxBytes: -1)

    #expect(!support.accepts(.file, paddedSize: 0))
    #expect(!support.accepts(.file, paddedSize: -1))
  }

  @Test("should accept nothing from a peer that is unknown or lacks the capability")
  func acceptsNothingElse() {
    #expect(!PeerAttachmentSupport.unknown.accepts(.image, paddedSize: 1))
    #expect(!PeerAttachmentSupport.unsupported.accepts(.image, paddedSize: 1))
  }
}
