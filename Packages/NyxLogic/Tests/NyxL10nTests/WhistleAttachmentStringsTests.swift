import Foundation
import Testing

@testable import NyxL10n

/// Pins the three warnings of the source app (`docs/protocols/attachments.md`), the modal they are
/// shown in, and what the source is told about the organisation's answer: the English texts as the
/// design writes them, and every language the app ships carrying each of them, none left empty or
/// in English.
///
/// The port of nyx-android `WhistleAttachmentStringsTest`, on the strings of the built bundle. Its
/// case `should give each warning its own text` pins the mapping from `WhistleAttachmentWarning`
/// to these strings, which lives in NyxDesignSystem, so it is ported in NyxDesignSystemTests
/// (`WhistleAttachmentWarningTextTests`).
struct WhistleAttachmentStringsTests {
  static let keys: [L10nKey] = [
    .attachmentWhistleWarningPhoto,
    .attachmentWhistleWarningDocument,
    .attachmentWhistleWarningVoice,
    .attachmentErrorNotAccepted,
    .attachmentStateUnopenableByOrganisation,
    .attachmentWhistleWarningCancel,
    .attachmentWhistleWarningContinue,
    .attachmentWhistleWarningSend,
    .attachmentWhistleKeepName,
    .attachmentWhistleKeepNameSupporting,
    .attachmentWhistleKeepNameStateOn,
    .attachmentWhistleKeepNameStateOff,
  ]

  @Test("should use the English texts of the design")
  func englishTexts() throws {
    let localizer = try isolatedLocalizer()
    let english = { (key: L10nKey) in localizer.format(key.rawValue, in: .english) }

    #expect(
      english(.attachmentWhistleWarningPhoto)
        == "A photo can identify your phone and where it was taken; screenshots show your screen size."
    )
    #expect(
      english(.attachmentWhistleWarningDocument)
        == "What survives inside the file: author names, edit history and comments, embedded images with their EXIF, printer tracking dots, and the content itself."
    )
    #expect(english(.attachmentWhistleWarningVoice) == "Your voice can identify you")
    #expect(english(.attachmentErrorNotAccepted) == "The organisation doesn't accept this file")
    #expect(
      english(.attachmentStateUnopenableByOrganisation) == "Couldn't be opened by the organisation"
    )
  }

  @Test("should translate the not-accepted line into every shipped language, as its own text")
  func notAcceptedTranslated() throws {
    let localizer = try isolatedLocalizer()
    let english = localizer.format(L10nKey.attachmentErrorNotAccepted.rawValue, in: .english)

    for language in translatedLanguages {
      let text = localizer.format(L10nKey.attachmentErrorNotAccepted.rawValue, in: language)
      #expect(text?.isEmpty == false, "\(language.rawValue): missing or empty")
      #expect(text != english, "\(language.rawValue): still in English")
    }
  }

  @Test("should translate every warning into every shipped language")
  func everyWarningTranslated() throws {
    let localizer = try isolatedLocalizer()

    for language in translatedLanguages {
      for key in Self.keys {
        let text = localizer.format(key.rawValue, in: language)
        let english = localizer.format(key.rawValue, in: .english)
        #expect(text?.isEmpty == false, "\(language.rawValue): \(key.rawValue) is missing or empty")
        #expect(text != english, "\(language.rawValue): \(key.rawValue) is still in English")
      }
    }
  }
}
