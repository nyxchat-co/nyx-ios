import NyxBlobCrypto

/// The download call of the blob transports (`docs/protocols/attachments.md`, "Mediator control
/// frames and transport"): one GET of an object from an offset. `BlobHttpClient` implements it; the
/// transfer layer reaches it through this port, so its tests answer with fakes.
///
/// The call throws only `CancellationError`; every other failure is a `BlobGetResult.failed`.
public protocol BlobDownloads: Sendable {
  /// `BlobHttpClient.get(target:blobId:ciphertextSize:offset:sink:)`.
  func get(
    target: BlobTarget, blobId: String, ciphertextSize: Int64, offset: Int64, sink: any BlobByteSink
  ) async throws -> BlobGetResult
}
