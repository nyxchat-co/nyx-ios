import Foundation
import NyxDomain
import NyxL10n
import Testing

@testable import NyxDesignSystem

/// The mapping from a whistle attachment warning to its text: the case of nyx-android's
/// `WhistleAttachmentStringsTest` that pins it, with the same name. The texts themselves are
/// pinned in NyxL10nTests (`WhistleAttachmentStringsTests`).
struct WhistleAttachmentWarningTextTests {
  @Test("should give each warning its own text")
  func eachWarningHasItsText() {
    #expect(whistleAttachmentWarningText(.photo) == .attachmentWhistleWarningPhoto)
    #expect(whistleAttachmentWarningText(.document) == .attachmentWhistleWarningDocument)
    #expect(whistleAttachmentWarningText(.voice) == .attachmentWhistleWarningVoice)
  }
}

/// The values the whistle components pick from their inputs: which logo URL is fetched, which
/// input of a confirmation confirms, the banner's colours and the alphas Android's
/// `WhistleDefaults` gives them.
struct WhistleComponentTests {
  @Test("fetches a logo only from an https URL, the prefix matched case for case")
  func safeLogoURL() {
    #expect(
      OrgLogo.safeLogoURL("https://mediator.example/logos/demo.png")
        == URL(string: "https://mediator.example/logos/demo.png"))
    #expect(OrgLogo.safeLogoURL("http://mediator.example/logos/demo.png") == nil)
    #expect(OrgLogo.safeLogoURL("HTTPS://mediator.example/logos/demo.png") == nil)
    #expect(OrgLogo.safeLogoURL("/logos/demo.png") == nil)
    #expect(OrgLogo.safeLogoURL("") == nil)
    #expect(OrgLogo.safeLogoURL(nil) == nil)
  }

  @Test("confirms on the confirming button only; cancel, the scrim and escape dismiss")
  func confirmationInputs() {
    let confirming = WhistleConfirmationInput.allCases.filter(\.confirms)
    #expect(confirming == [.confirmButton])
  }

  @Test("answers nothing on a disabled confirm button; cancel, the scrim and escape still dismiss")
  func confirmationInputsWhileDisabled() {
    for input in WhistleConfirmationInput.allCases {
      let enabled = input.answer(confirmEnabled: true)
      let disabled = input.answer(confirmEnabled: false)
      if input == .confirmButton {
        #expect(enabled == .confirm && disabled == nil)
      } else {
        #expect(enabled == .dismiss && disabled == .dismiss, "\(input)")
      }
    }
  }

  @Test("uses Android's WhistleDefaults alphas")
  func defaults() {
    #expect(WhistleDefaults.surfaceAlpha == 0.05)
    #expect(WhistleDefaults.borderAlpha == 0.15)
    #expect(WhistleDefaults.fieldAlpha == 0.08)
    #expect(WhistleDefaults.labelAlpha == 1)
    #expect(WhistleDefaults.supportingAlpha == 0.6)
    #expect(WhistleDefaults.secondaryAlpha == 0.75)
    #expect(WhistleDefaults.placeholderAlpha == 0.4)
    #expect(WhistleDefaults.inactiveAlpha == 0.45)
    #expect(WhistleDefaults.statusChipAlpha == 0.18)
    #expect(WhistleDefaults.scrimAlpha == 0.5)
    #expect(WhistleDefaults.progressAlpha == 0.7)
  }
}
