import Foundation

/// The upload calls of the blob transports (`docs/protocols/attachments.md`, "Mediator control
/// frames and transport"): one PUT of a byte range and the status query. `BlobHttpClient`
/// implements it; the transfer layer reaches it through this port, so its tests answer with fakes.
///
/// Each call throws only `CancellationError`; every other failure is a `BlobPutResult.failed`.
public protocol BlobUploads: Sendable {
  /// `BlobHttpClient.put(target:ciphertextSize:file:offset:length:)`.
  func put(target: BlobTarget, ciphertextSize: Int64, file: URL, offset: Int64, length: Int64)
    async throws -> BlobPutResult

  /// `BlobHttpClient.queryUpload(target:ciphertextSize:)`.
  func queryUpload(target: BlobTarget, ciphertextSize: Int64) async throws -> BlobPutResult
}
