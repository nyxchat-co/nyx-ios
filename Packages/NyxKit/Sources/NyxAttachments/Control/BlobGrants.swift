/// The `blob-*` requests the transfer layer makes (`docs/protocols/attachments.md`, "Mediator
/// control frames and transport"): an upload grant and a delete for the sender, a download grant
/// for the receiver. The port of nyx-android's `data/attachments/control/BlobGrants.kt`.
/// `BlobControl` implements it; the transfer layer reaches it through this port, so its tests
/// answer with fakes.
///
/// Each call throws only `CancellationError`; every other failure is a `BlobControlResult.failed`.
public protocol BlobGrants: Sendable {
  /// `BlobControl.requestUpload(ciphertextSize:transports:)`.
  func requestUpload(ciphertextSize: Int64, transports: [BlobTransport]) async throws
    -> BlobControlResult<BlobUploadGrant>

  /// `BlobControl.requestDownload(blobId:ciphertextSize:transports:)`.
  func requestDownload(blobId: String, ciphertextSize: Int64, transports: [BlobTransport])
    async throws -> BlobControlResult<BlobDownloadGrant>

  /// `BlobControl.delete(blobId:)`.
  func delete(blobId: String) async throws -> BlobControlResult<Void>
}
