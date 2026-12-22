import NyxDomain

/// One warning Send waits on in a whistle thread (`docs/protocols/attachments.md`), as its modal
/// draws it: nyx-android's `WhistleConfirmation`. The photo warning, with Cancel and Continue, or a
/// document's sheet, with its "Keep the original name" choice, Cancel and Send. A voice note's
/// warning is not one of these: it stays on the held note's chip, so it is in view before the note
/// is sent.
///
/// The modal that draws it is S12.7's (`WhistleAttachmentWarningModal`).
public struct WhistleConfirmation: Sendable, Hashable, CustomStringConvertible,
  CustomDebugStringConvertible
{
  /// Which warning the modal shows.
  public var warning: WhistleAttachmentWarning
  /// The document a `.document` sheet is for; nil for the photo warning.
  public var sourceUri: String?
  /// The provider's name of that document, which the sheet names it by; nil when the provider names
  /// nothing, and for the photo warning.
  public var displayName: String?
  /// The sheet's choice, off until the user turns it on: off sends the document as
  /// `document.<ext>`, on under its picked name.
  public var keepOriginalName: Bool

  public init(
    _ warning: WhistleAttachmentWarning,
    sourceUri: String? = nil,
    displayName: String? = nil,
    keepOriginalName: Bool = false
  ) {
    self.warning = warning
    self.sourceUri = sourceUri
    self.displayName = displayName
    self.keepOriginalName = keepOriginalName
  }

  /// The URI and the name stay out, so a confirmation never leaks its document into a log.
  public var description: String {
    "WhistleConfirmation(warning=\(warning.rawValue), keepOriginalName=\(keepOriginalName))"
  }

  public var debugDescription: String { description }
}

/// The warnings Send on `items` waits on in a whistle thread, in the order they are shown:
/// the photo warning first when the selection holds a photo and the source `hasSentImage` there not
/// yet (`WhistleAttachmentWarning.of`), then one sheet per document, in selection order. Empty when
/// nothing needs saying, and the items go at once.
func whistleConfirmationsFor(_ items: [PendingAttachment], hasSentImage: Bool)
  -> [WhistleConfirmation]
{
  var confirmations: [WhistleConfirmation] = []
  if items.contains(where: { $0.kind == .image }),
    let warning = WhistleAttachmentWarning.of(.image, hasSentImage: hasSentImage)
  {
    confirmations.append(WhistleConfirmation(warning))
  }
  for document in items where document.kind == .file {
    confirmations.append(
      WhistleConfirmation(
        .document, sourceUri: document.sourceUri, displayName: document.displayName))
  }
  return confirmations
}
