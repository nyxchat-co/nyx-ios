import NyxDesignSystem
import NyxDomain

/// The media of one attachment message, as its bubble draws it (`docs/protocols/attachments.md`,
/// "On the device"): one `AttachmentUi` per item, in item order. nyx-android's `MediaSummary`. A
/// row holds this instead of the domain list, so what each tile offers is decided once per list
/// rebuild.
public struct MediaSummary: Sendable, Hashable {
  /// The message's items, mapped by `Attachment.toAttachmentUi`.
  public var items: [AttachmentUi]
  /// Why the message failed to send, when the transfer layer knows gives it a line; nil for
  /// a message that is not failed, or failed for a reason the row's own "Not sent" covers.
  public var failure: AttachmentSendFailure?

  public init(items: [AttachmentUi], failure: AttachmentSendFailure? = nil) {
    self.items = items
    self.failure = failure
  }

  /// Whether the message's send can still be cancelled: it is ours, and still `sending` or
  /// `failed`, so its descriptor has not left. False for a message sent, however
  /// its items stand, since nothing can take a descriptor back.
  public var canCancel: Bool {
    items.contains { $0.actions.contains(.cancel) }
  }
}
