import Foundation
import NyxFoundation
import NyxNetwork
import NyxProtocol
import os

/// The `blob-*` requests of `docs/protocols/attachments.md`, "Mediator control frames and
/// transport" over the one control client (`MediatorControlClient`): an upload grant, a download
/// grant, and a delete.
///
/// Each call is one attempt. It goes out only on a connection whose session lists `blob/1`
/// (`MediatorFeature.blob`), so a mediator without the feature, and every mediator before
/// navia-server 1.2.8, is sent nothing. The body is exactly what the attachments protocol writes,
/// with `session` set by the control client, under a fresh UUID v4 id. The answer is read strictly:
/// the reply type the request expects, then the members `BlobGrantCodec` checks. A member the
/// attachments protocol does not name is ignored.
///
/// Every failure comes back as a `BlobControlFailure`, whose `retry` says what the caller does
/// next; only a `CancellationError` is thrown. Waiting for a connection, retrying and backing off
/// belong to the transfer layer.
///
/// **The two-connection rule**. A connection whose AUTH ACK
/// carried no session, whose session does not list `blob/1`, or whose mediator ACKed a `blob-*`
/// request as an unknown type, lacks `blob/1`. That is transient, as a rollout can leave a client
/// on an old revision for up to an hour, so `BlobControlFailure.featureMissing` is permanent only
/// when this connection and the one before it both lacked it. This type follows every
/// authenticated connection from the moment it is built until it is released, in a task of its
/// own, so a connection that served `blob/1` between two that lacked it breaks the run even when
/// nothing was asked on it. A connection that lists `blob/1` counts as serving it until a request
/// on it is ACKed as unknown.
///
/// No blob id, URL, handle, token, nonce or request id reaches a log line or a description: the
/// results name transports, times, codes and the member a reply broke.
public final class BlobControl: BlobGrants, Sendable {
  private let controlClient: MediatorControlClient
  private let log: NyxLog
  private let judge: ConnectionJudge
  private let following: Task<Void, Never>

  /// The blob requests over `controlClient`. It starts following `controlClient`'s connections at
  /// once.
  public convenience init(controlClient: MediatorControlClient) {
    self.init(controlClient: controlClient, log: NyxLog(.attachments))
  }

  init(controlClient: MediatorControlClient, log: NyxLog) {
    self.controlClient = controlClient
    self.log = log
    let judge = ConnectionJudge()
    self.judge = judge
    // The stream is made here, so no connection authenticated after this init goes unseen
    let connections = controlClient.observeConnection()
    following = Task {
      for await connection in connections { judge.observe(connection) }
    }
  }

  deinit {
    following.cancel()
  }

  /// The id of the newest connection judged, or nil before the first: for tests, which wait for
  /// a connection to be judged.
  var judgedConnectionID: Int? { judge.judgedConnectionID }

  /// Asks for a grant to upload an object of `ciphertextSize` bytes, the exact `ct_size`, over
  /// `transports` in order of preference: `[relay]` for every conversation.
  public func requestUpload(ciphertextSize: Int64, transports: [BlobTransport]) async throws
    -> BlobControlResult<BlobUploadGrant>
  {
    guard
      let members = BlobGrantCodec.uploadMembers(
        ciphertextSize: ciphertextSize, transports: transports)
    else { return .failed(.invalidRequest) }
    return try await request(BlobGrantCodec.typeUpload, members, BlobGrantCodec.typeUploadGrant) {
      try BlobGrantCodec.uploadGrantOf($0, transports: transports)
    }
  }

  /// Asks for a grant to download `blobId`, whose descriptor says it is `ciphertextSize` bytes,
  /// over `transports` in order of preference. A grant whose `ct_size` is not `ciphertextSize` is
  /// refused. `gone` comes back as `BlobControlFailure.refused` with `NackCode.gone`: the item has
  /// expired.
  public func requestDownload(blobId: String, ciphertextSize: Int64, transports: [BlobTransport])
    async throws -> BlobControlResult<BlobDownloadGrant>
  {
    guard
      let members = BlobGrantCodec.downloadMembers(
        blobId: blobId, ciphertextSize: ciphertextSize, transports: transports)
    else { return .failed(.invalidRequest) }
    return try await request(
      BlobGrantCodec.typeDownload, members, BlobGrantCodec.typeDownloadGrant
    ) {
      try BlobGrantCodec.downloadGrantOf(
        $0, blobId: blobId, ciphertextSize: ciphertextSize, transports: transports)
    }
  }

  /// Deletes `blobId`, which this account uploaded. Deleting is idempotent on the
  /// mediator; a `gone` comes back as `BlobControlFailure.refused` with `NackCode.gone`, and the
  /// blob is gone either way.
  public func delete(blobId: String) async throws -> BlobControlResult<Void> {
    guard let members = BlobGrantCodec.deleteMembers(blobId: blobId) else {
      return .failed(.invalidRequest)
    }
    return try await request(BlobGrantCodec.typeDelete, members, BlobGrantCodec.typeDeleted) {
      try BlobGrantCodec.deletedOf($0, blobId: blobId)
    }
  }

  /// Sends `members` as one control frame of `type` that needs `blob/1`, and reads the answer: a
  /// content reply of `replyType` through `read`, a NACK, or what the control client reports.
  private func request<Value: Sendable>(
    _ type: String,
    _ members: JSONObject,
    _ replyType: String,
    read: (JSONObject) throws -> Value
  ) async throws -> BlobControlResult<Value> {
    judge.observe(controlClient.connection)
    let connectionID = controlClient.connection?.id
    let outcome: BlobControlResult<Value>
    switch try await controlClient.request(type, requires: [.blob], members: members) {
    case .replied(let type, let body):
      outcome =
        BlobGrantCodec.sameText(type, replyType)
        ? BlobGrantCodec.readReply(body, log: log, read)
        : BlobGrantCodec.badReply(.type, log: log)
    case .nacked(let code, let retryAfterSeconds):
      outcome = .failed(
        .refused(code: BlobGrantCodec.codeOf(code), retryAfterSeconds: retryAfterSeconds))
    case .acked:
      // A mediator that ACKs the type serves it no more than one that does not list it
      if let connectionID { judge.markLacking(connectionID) }
      outcome = .failed(judge.featureMissing())
    case .notSent(let reason):
      switch reason {
      case .noSession, .featureNotListed:
        judge.observe(controlClient.connection)
        outcome = .failed(judge.featureMissing())
      default:
        outcome = .failed(.notSent(reason))
      }
    case .timedOut:
      outcome = .failed(.unanswered(connectionLost: false))
    case .connectionLost:
      outcome = .failed(.unanswered(connectionLost: true))
    }
    log.debug("\(BlobGrantCodec.shortName(of: type)): \(outcome.description)")
    return outcome
  }
}

/// The two-connection rule's state: the newest connection judged, whether it lacks `blob/1`, and
/// how many connections in a row lacked it before that one. Kotlin's `synchronized(lock)` fields.
private final class ConnectionJudge: Sendable {
  private struct State {
    /// The newest connection judged, by id, or nil before the first.
    var judgedConnectionID: Int?
    /// Whether that connection lacks `blob/1`; a listing connection can still turn out to lack it.
    var judgedLacking = false
    /// How many connections in a row lacked `blob/1` right before the one judged.
    var lackingBefore = 0
  }

  /// How many connections in a row must lack `blob/1` before an item fails.
  private static let connectionsBeforeFailing = 2

  private let state = OSAllocatedUnfairLock(initialState: State())

  var judgedConnectionID: Int? { state.withLock { $0.judgedConnectionID } }

  /// Judges `connection` when it is newer than the one judged last.
  func observe(_ connection: MediatorConnection?) {
    guard let connection else { return }
    state.withLock { state in
      if let judged = state.judgedConnectionID, connection.id <= judged { return }
      state.lackingBefore =
        state.judgedConnectionID != nil && state.judgedLacking ? state.lackingBefore + 1 : 0
      state.judgedConnectionID = connection.id
      state.judgedLacking = !connection.lists(.blob)
    }
  }

  /// The connection `connectionID` ACKed a `blob-*` request as an unknown type: it lacks
  /// `blob/1`.
  func markLacking(_ connectionID: Int) {
    state.withLock { state in
      if connectionID == state.judgedConnectionID { state.judgedLacking = true }
    }
  }

  func featureMissing() -> BlobControlFailure {
    state.withLock { state in
      .featureMissing(
        permanent: state.judgedLacking
          && state.lackingBefore + 1 >= Self.connectionsBeforeFailing)
    }
  }
}
