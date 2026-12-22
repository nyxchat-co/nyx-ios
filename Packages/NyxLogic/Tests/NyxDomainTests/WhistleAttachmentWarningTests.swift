import Testing

@testable import NyxDomain

/// `WhistleAttachmentWarning` (`docs/protocols/attachments.md`): which warning comes before which
/// item.
struct WhistleAttachmentWarningTests {
  @Test(
    "should warn before the first photo only, before every document and with every voice note")
  func warnings() {
    #expect(WhistleAttachmentWarning.of(.image, hasSentImage: false) == .photo)
    #expect(WhistleAttachmentWarning.of(.image, hasSentImage: true) == nil)
    for hasSentImage in [false, true] {
      #expect(WhistleAttachmentWarning.of(.file, hasSentImage: hasSentImage) == .document)
      #expect(WhistleAttachmentWarning.of(.voice, hasSentImage: hasSentImage) == .voice)
      #expect(WhistleAttachmentWarning.of(.video, hasSentImage: hasSentImage) == nil)
    }
  }
}
