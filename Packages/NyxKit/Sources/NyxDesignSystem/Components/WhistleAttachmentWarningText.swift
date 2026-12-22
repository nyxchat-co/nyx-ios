import NyxDomain
import NyxL10n

/// The string of each warning of the source app (`docs/protocols/attachments.md`): nyx-android's
/// `whistleAttachmentWarningText`, which the whistle attachment warning modal shows.
///
/// In the design system, beside the whistle components, as the chat screen that raises the warning
/// and the Whistles screens are separate modules.
public func whistleAttachmentWarningText(_ warning: WhistleAttachmentWarning) -> L10nKey {
  switch warning {
  case .photo: .attachmentWhistleWarningPhoto
  case .document: .attachmentWhistleWarningDocument
  case .voice: .attachmentWhistleWarningVoice
  }
}
