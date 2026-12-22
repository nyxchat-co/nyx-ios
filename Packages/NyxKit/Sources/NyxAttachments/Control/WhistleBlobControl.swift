import Foundation
import NyxDomain
import NyxFoundation
import NyxProtocol
import os

/// The `blob-*` requests of one whistle account (`docs/protocols/attachments.md`), asked on that
/// account's own link to the mediator's onion service (`WhistleControl`) and on no other: never the
/// main socket, never `BlobControl`. The bodies and the strict reading of the answers are the main
/// account's (`BlobGrantCodec`); what differs is who sends the frame and the `target`.
///
/// An onion account may hold a blob only with an organisation, so every `blob-upload` and
/// `blob-download` names it in `target` (`DEPLOYMENT.md`, "Blobs on the onion listener"): the
/// organisation's opener DID while the whistle is pending, the thread DID the gateway bound
/// afterwards. `target` is read for each request, so a thread that was accepted meanwhile asks for
/// the thread DID. A `blob-delete` names none, and only the owner of the blob may do it. With no
/// target (the thread has no organisation participant) the request is
/// `BlobControlFailure.invalidRequest`, sent nowhere.
///
/// **A whistle that is over asks nothing.** `isOpen` is read before every request: a thread that is
/// closed, or gone, is `BlobControlFailure.invalidRequest`, sent nowhere, so the request does not
/// reach the link, which would make one anew for the account the whistle retired and dial as it.
/// The caller settles the item on that answer.
///
/// **The two-connection rule** (`docs/protocols/attachments.md`, "Mediator control frames and
/// transport") holds per account, over its link's sockets: a socket whose session does not list
/// `blob/1`, or whose mediator ACKed a `blob-*` request as an unknown type, lacks it, which is
/// `BlobControlFailure.featureMissing` and permanent only when this socket and the one before it
/// both lacked it. `featureJudge` is the account's, so it outlives this object.
///
/// No blob id, URL, handle, token, nonce, target or request id reaches a log line.
public final class WhistleBlobControl: BlobGrants, Sendable {
  private let whistleDid: String
  private let isOpen: @Sendable () async throws -> Bool
  private let target: @Sendable () async throws -> String?
  private let control: any WhistleControl
  private let featureJudge: BlobFeatureJudge
  private let needsTarget: Bool
  private let timeout: Duration
  private let log: NyxLog

  public init(
    whistleDid: String,
    isOpen: @escaping @Sendable () async throws -> Bool,
    target: @escaping @Sendable () async throws -> String?,
    control: any WhistleControl,
    featureJudge: BlobFeatureJudge,
    needsTarget: Bool = true,
    timeout: Duration = AppConstants.Whistle.sendConfirmTimeout,
    log: NyxLog = NyxLog(.attachments)
  ) {
    self.whistleDid = whistleDid
    self.isOpen = isOpen
    self.target = target
    self.control = control
    self.featureJudge = featureJudge
    self.needsTarget = needsTarget
    self.timeout = timeout
    self.log = log
  }

  /// The organisation a whistle's grant names. A mailbox's grant names nobody: the mediator holds
  /// it to a main account's rules, and the blob is for whoever has its id, so one grant serves
  /// every recipient of a group.
  private func grantTarget() async throws -> Target? {
    guard needsTarget else { return Target(value: nil) }
    return try await target().map { Target(value: $0) }
  }

  private struct Target { let value: String? }

  public func requestUpload(ciphertextSize: Int64, transports: [BlobTransport]) async throws
    -> BlobControlResult<BlobUploadGrant>
  {
    guard try await isOpen(), let organisation = try await grantTarget(),
      let members = BlobGrantCodec.uploadMembers(
        ciphertextSize: ciphertextSize, transports: transports, target: organisation.value)
    else { return .failed(.invalidRequest) }
    return try await request(
      BlobGrantCodec.typeUpload, members, BlobGrantCodec.typeUploadGrant
    ) {
      try BlobGrantCodec.uploadGrantOf($0, transports: transports)
    }
  }

  public func requestDownload(blobId: String, ciphertextSize: Int64, transports: [BlobTransport])
    async throws -> BlobControlResult<BlobDownloadGrant>
  {
    guard try await isOpen(), let organisation = try await grantTarget(),
      let members = BlobGrantCodec.downloadMembers(
        blobId: blobId, ciphertextSize: ciphertextSize, transports: transports,
        target: organisation.value)
    else { return .failed(.invalidRequest) }
    return try await request(
      BlobGrantCodec.typeDownload, members, BlobGrantCodec.typeDownloadGrant
    ) {
      try BlobGrantCodec.downloadGrantOf(
        $0, blobId: blobId, ciphertextSize: ciphertextSize, transports: transports)
    }
  }

  public func delete(blobId: String) async throws -> BlobControlResult<Void> {
    guard try await isOpen(), let members = BlobGrantCodec.deleteMembers(blobId: blobId) else {
      return .failed(.invalidRequest)
    }
    return try await request(BlobGrantCodec.typeDelete, members, BlobGrantCodec.typeDeleted) {
      try BlobGrantCodec.deletedOf($0, blobId: blobId)
    }
  }

  private func request<Value: Sendable>(
    _ type: String,
    _ members: JSONObject,
    _ replyType: String,
    read: (JSONObject) throws -> Value
  ) async throws -> BlobControlResult<Value> {
    let reply = try await control.request(
      whistleDid: whistleDid, type: type, requires: [.blob], members: members, timeout: timeout)
    let connectionId = reply.connectionId
    let outcome: BlobControlResult<Value>
    switch reply.result {
    case .replied(let type, let body):
      if BlobGrantCodec.sameText(type, replyType) {
        featureJudge.served(connectionId)
        outcome = BlobGrantCodec.readReply(body, log: log, read)
      } else {
        outcome = BlobGrantCodec.badReply(.type, log: log)
      }
    case .nacked(let code, let retryAfterSeconds):
      featureJudge.served(connectionId)
      outcome = .failed(
        .refused(code: BlobGrantCodec.codeOf(code), retryAfterSeconds: retryAfterSeconds))
    case .acked:
      // A mediator that ACKs the type serves it no more than one that does not list it
      outcome = .failed(.featureMissing(permanent: featureJudge.lacking(connectionId)))
    case .notSent(let reason):
      switch reason {
      case .noSession, .featureNotListed:
        outcome = .failed(.featureMissing(permanent: featureJudge.lacking(connectionId)))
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

/// The two-connection rule for one whistle account: whether `blob/1` is lacking for good. A socket
/// that lacks it is transient, as a rollout can leave a mediator on an old revision for up to an
/// hour; the item fails only when the socket and the one before it both lacked it. A socket that
/// served a `blob-*` request breaks the run.
public final class BlobFeatureJudge: Sendable {
  /// How many connections in a row must lack `blob/1` before an item fails.
  private static let connectionsBeforeFailing = 2

  private struct State {
    var lackingConnection = 0
    var lackingRun = 0
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  public init() {}

  /// A request on `connectionId` was answered as a mediator that serves `blob/1` answers.
  func served(_ connectionId: Int) {
    state.withLock { state in
      if connectionId != 0 { state.lackingRun = 0 }
    }
  }

  /// `connectionId` lacks `blob/1`; true when this and the socket before it both did.
  func lacking(_ connectionId: Int) -> Bool {
    state.withLock { state in
      if connectionId != 0, connectionId != state.lackingConnection {
        state.lackingRun += 1
        state.lackingConnection = connectionId
      }
      return state.lackingRun >= Self.connectionsBeforeFailing
    }
  }
}
