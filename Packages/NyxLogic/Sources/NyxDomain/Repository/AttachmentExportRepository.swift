/// Received items taken out of the app at the user's tap (`docs/protocols/attachments.md`, "On the
/// device"): saved into a document the user created, or handed to another app through a copy that
/// lives for one hand-off.
///
/// Every call decrypts under the session check, and every action is checked against what the item
/// offers again, whatever the UI showed.
public protocol AttachmentExportRepository: Sendable {
  /// What `attachmentId` offers, with the name and the type a save of it creates, both from what
  /// its bytes are (`docs/protocols/attachments.md`, "Descriptor: `navia-media/1.0/attachment`").
  /// Its first bytes are decrypted and sniffed for it, since what may go to another app depends on
  /// them; a save takes the type the download sniffed when there is one. Nothing is offered for an
  /// item that is gone, not on this device, or whose content does not open, nor while the session
  /// is locked.
  func options(attachmentId: String) async throws -> ExportOptions

  /// "Open with" or "Share" of `attachmentId`: its content is decrypted into a copy that only the
  /// app the UI hands it to can read.
  ///
  /// - Returns: `ExportAttachmentResult.handedOff`, or `ExportAttachmentResult.refused` with
  ///   nothing left behind.
  func deliver(attachmentId: String, action: ExportAction) async throws -> ExportAttachmentResult

  /// "Save to device" of `attachmentId` into `documentUri`, the document the user created: the
  /// content streams into it, with no copy anywhere else.
  ///
  /// - Returns: `ExportAttachmentResult.saved`, or `ExportAttachmentResult.refused`, the document
  ///   deleted where its provider allows.
  func save(attachmentId: String, documentUri: String) async throws -> ExportAttachmentResult

  /// The other app returned from `ticket`: its copy is deleted now.
  func finished(ticket: ExportHandoff) async throws
}
