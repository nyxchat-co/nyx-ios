import Foundation
import NyxBlobCrypto
import NyxDomain
import NyxTestSupport
import os

@testable import NyxAttachments

/// Upload and download grants answered from queues, each request recorded, and every delete
/// recorded and answered from a queue: nyx-android's `FakeBlobGrants`.
final class FakeBlobGrants: BlobGrants {
  /// One upload request: the size and the transports it asked for.
  struct UploadRequest: Hashable, Sendable {
    let ciphertextSize: Int64
    let transports: [BlobTransport]
  }

  /// One download request: the blob, the size and the transports it asked for.
  struct DownloadRequest: Hashable, Sendable {
    let blobId: String
    let ciphertextSize: Int64
    let transports: [BlobTransport]
  }

  private struct State {
    var deleted: [String] = []
    var deleteAnswers: [BlobControlResult<Void>] = []
    var uploadAnswers: [BlobControlResult<BlobUploadGrant>] = []
    var uploadRequests: [UploadRequest] = []
    var downloadAnswers: [BlobControlResult<BlobDownloadGrant>] = []
    var downloadRequests: [DownloadRequest] = []
    var onRequest: @Sendable (Int) async throws -> Void = { _ in }
    var onDownloadRequest: @Sendable () async throws -> Void = {}
    var onDelete: @Sendable (String) async throws -> Void = { _ in }
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  /// The blob ids deleted so far, in order.
  var deleted: [String] { state.withLock { $0.deleted } }

  var uploadRequests: [UploadRequest] { state.withLock { $0.uploadRequests } }

  var downloadRequests: [DownloadRequest] { state.withLock { $0.downloadRequests } }

  /// The download answers not taken yet.
  var downloadAnswersLeft: Int { state.withLock { $0.downloadAnswers.count } }

  /// Answers the next deletes with `answer`, in order, ahead of the default success.
  func answerDelete(_ answer: BlobControlResult<Void>) {
    state.withLock { $0.deleteAnswers.append(answer) }
  }

  /// Called with the index of each upload request, before an answer is taken: lets a test throw
  /// one.
  func onRequest(_ onRequest: @escaping @Sendable (Int) async throws -> Void) {
    state.withLock { $0.onRequest = onRequest }
  }

  /// Called inside each download request, before an answer is taken: lets a test hold one in
  /// flight.
  func onDownloadRequest(_ onDownloadRequest: @escaping @Sendable () async throws -> Void) {
    state.withLock { $0.onDownloadRequest = onDownloadRequest }
  }

  /// Called with the blob id of each delete, after it is recorded and before it answers: lets a
  /// test look at the rows while the delete is out.
  func onDelete(_ onDelete: @escaping @Sendable (String) async throws -> Void) {
    state.withLock { $0.onDelete = onDelete }
  }

  /// A relay upload grant for `blobId`.
  func grant(blobId: String = testBlobID) {
    state.withLock {
      $0.uploadAnswers.append(
        .success(
          BlobUploadGrant(
            blobId: blobId, target: testRelayTarget, validForSeconds: 518_400, retentionDays: 30)))
    }
  }

  func fail(_ failure: BlobControlFailure) {
    state.withLock { $0.uploadAnswers.append(.failed(failure)) }
  }

  /// Answers the next upload request with `answer`, after those queued already.
  func answerUpload(_ answer: BlobControlResult<BlobUploadGrant>) {
    state.withLock { $0.uploadAnswers.append(answer) }
  }

  /// A relay download grant: a token valid for `validForSeconds`, 30 minutes at most.
  func grantDownload(
    ciphertextSize: Int64, blobId: String = testBlobID, validForSeconds: Int64 = 120
  ) {
    state.withLock {
      $0.downloadAnswers.append(
        .success(
          BlobDownloadGrant(
            blobId: blobId, target: testRelayTarget, ciphertextSize: ciphertextSize,
            validForSeconds: validForSeconds, expiresInSeconds: 2_505_600)))
    }
  }

  func failDownload(_ failure: BlobControlFailure) {
    state.withLock { $0.downloadAnswers.append(.failed(failure)) }
  }

  func requestUpload(ciphertextSize: Int64, transports: [BlobTransport]) async throws
    -> BlobControlResult<BlobUploadGrant>
  {
    let (index, onRequest) = state.withLock { state in
      state.uploadRequests.append(
        UploadRequest(ciphertextSize: ciphertextSize, transports: transports))
      return (state.uploadRequests.count - 1, state.onRequest)
    }
    try await onRequest(index)
    let answer = state.withLock { $0.uploadAnswers.isEmpty ? nil : $0.uploadAnswers.removeFirst() }
    guard let answer else { throw TestFailure("no grant answer queued") }
    return answer
  }

  func requestDownload(blobId: String, ciphertextSize: Int64, transports: [BlobTransport])
    async throws -> BlobControlResult<BlobDownloadGrant>
  {
    let onDownloadRequest = state.withLock { state in
      state.downloadRequests.append(
        DownloadRequest(blobId: blobId, ciphertextSize: ciphertextSize, transports: transports))
      return state.onDownloadRequest
    }
    try await onDownloadRequest()
    let answer = state.withLock {
      $0.downloadAnswers.isEmpty ? nil : $0.downloadAnswers.removeFirst()
    }
    guard let answer else { throw TestFailure("no download grant answer queued") }
    return answer
  }

  func delete(blobId: String) async throws -> BlobControlResult<Void> {
    let onDelete = state.withLock { state in
      state.deleted.append(blobId)
      return state.onDelete
    }
    try await onDelete(blobId)
    return state.withLock { state in
      state.deleteAnswers.isEmpty ? .success(()) : state.deleteAnswers.removeFirst()
    }
  }
}

/// A `VideoLengthProbe` that answers as the transcoder's probe would read the video the test
/// sets, and records every source it probes: nyx-android's `FakeVideoTranscoder.probeAnswer` and
/// `probes`.
final class FakeVideoLengthProbe: VideoLengthProbe {
  /// What the probe reads.
  enum Answer: Sendable {
    /// `VideoProbeOutcome.Refused(TOO_LONG)`.
    case tooLong
    /// `VideoProbeOutcome.Probed` of a video `durationMs` long.
    case probed(durationMs: Int64)
    /// `VideoProbeOutcome.Refused(FAILED)`: nothing reads.
    case failed
  }

  private let state = OSAllocatedUnfairLock(
    initialState: (answer: Answer.failed, probes: [String]()))

  var answer: Answer {
    get { state.withLock { $0.answer } }
    set { state.withLock { $0.answer = newValue } }
  }

  var probes: [String] { state.withLock { $0.probes } }

  func isTooLong(_ source: String) async -> Bool {
    state.withLock { state in
      state.probes.append(source)
      if case .tooLong = state.answer { return true }
      return false
    }
  }
}
