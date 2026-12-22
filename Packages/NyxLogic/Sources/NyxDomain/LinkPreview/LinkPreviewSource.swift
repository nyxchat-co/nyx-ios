public import NyxProtocol

/// Where a link preview comes from: the sender's phone loading the linked page
/// (`docs/protocols/whistles.md`, "Messages, receipts and the ratchet"). Receivers never call it.
/// Nyx-android's `LinkPreviewSource`.
public protocol LinkPreviewSource: Sendable {
  /// The preview of the https page at `url`, or nil when there is none to make. Never throws for
  /// a page that fails; it throws only the cancellation of the task that asked.
  func fetch(_ url: String) async throws -> LinkPreview?
}
