import Foundation
import NyxAttachments
import NyxDomain
import NyxOnion
import NyxProtocol
import NyxTor
import os

/// `WhistleBlobLanes` over the whistle account's link (`WhistleControl`) and Tor (`TorHttp`).
///
/// The account is the whistle DID, our own participant of the thread, and the `target` of every
/// grant is the organisation's: the thread's other participant, the opener DID while the whistle is
/// pending and the thread DID once the accept has bound it, read at each request. What an account
/// keeps beside its lane, across items and passes, is its two places for transfers, its onion host
/// and its judgement of `blob/1` (`TorBlobTransfers`, `BlobFeatureJudge`).
///
/// The transfers of a whistle share one isolation key with its link, the whistle DID, so its
/// circuits are its own and nothing else's. A mailbox's transfers run on `<DID>/blob`, apart from its
/// link, and that key's port goes back when the last transfer ends: the link may give its own port
/// back when it idles, and no transfer is under it.
///
/// A thread that is closed, or gone, has a lane whose grants and transfers refuse every call
/// (`WhistleBlobControl` and `TorBlobTransfers` read it at each one, so an upload target an item
/// stored or a download grant it holds is of no use): nothing of a whistle that is over reaches its
/// link or a Tor port, which the call would otherwise make anew for the account the whistle
/// retired.
///
/// A mailbox that writes nothing yet (`FirstWriteWait`) asks for no grant: each ask is answered as
/// one whose link is down, so its items wait. A linked device asks no delete from a mailbox: the
/// blob may be one the account was granted or another device uploaded, so it is left to expire.
public final class TorWhistleBlobLanes: WhistleBlobLanes, Sendable {
  private final class Account: Sendable {
    let places = Places(TorBlobTransfers.places)
    let hostIndex = OnionHostIndex()
    let judge = BlobFeatureJudge()
    let inFlight: InFlight

    init(release: (@Sendable () -> Void)?) {
      inFlight = InFlight(release: release)
    }
  }

  private let threads: any WhistleThreads
  private let control: any WhistleControl
  private let onionHosts: OnionHosts
  private let foreground: @Sendable () -> Bool
  private let newSender: @Sendable (String) async throws -> any BlobRequestSender
  private let release: @Sendable (String) -> Void
  /// Whether this device leaves the blobs of its mailboxes to expire: a linked one.
  private let leavesBlobs: @Sendable () async -> Bool
  private let accounts = OSAllocatedUnfairLock(initialState: [String: Account]())

  /// The lanes of the app: transfers through the Tor session of `torHttp` for each whistle DID.
  public convenience init(
    threads: any WhistleThreads, control: any WhistleControl, torHttp: TorHttp,
    onionHosts: OnionHosts, foreground: @escaping @Sendable () -> Bool,
    firstWriteHeld: @escaping @Sendable (String) async -> Bool,
    leavesBlobs: @escaping @Sendable () async -> Bool
  ) {
    self.init(
      threads: threads, control: control, onionHosts: onionHosts, foreground: foreground,
      firstWriteHeld: firstWriteHeld, leavesBlobs: leavesBlobs,
      newSender: { TorBlobSender(session: try await torHttp.session(for: $0)) },
      release: { torHttp.release($0) })
  }

  init(
    threads: any WhistleThreads, control: any WhistleControl, onionHosts: OnionHosts,
    foreground: @escaping @Sendable () -> Bool,
    firstWriteHeld: @escaping @Sendable (String) async -> Bool,
    leavesBlobs: @escaping @Sendable () async -> Bool,
    newSender: @escaping @Sendable (String) async throws -> any BlobRequestSender,
    release: @escaping @Sendable (String) -> Void = { _ in }
  ) {
    self.release = release
    self.leavesBlobs = leavesBlobs
    self.threads = threads
    self.control = UnheldControl(control: control, isHeld: firstWriteHeld)
    self.onionHosts = onionHosts
    self.foreground = foreground
    self.newSender = newSender
  }

  public func laneOf(conversationId: String) async throws -> BlobLane? {
    let threads = threads
    let thread: @Sendable () async throws -> WhistleThread? = {
      try await threads.thread(conversationId: conversationId)
    }
    guard let first = try await thread() else { return nil }
    let whistleDid = first.whistleDid
    let isolationKey = first.isMailbox ? Self.blobKey(of: whistleDid) : whistleDid
    let releasePort: (@Sendable () -> Void)? =
      first.isMailbox ? { @Sendable [release] in release(isolationKey) } : nil
    let account = accounts.withLock { accounts -> Account in
      if let kept = accounts[whistleDid] { return kept }
      let made = Account(release: releasePort)
      accounts[whistleDid] = made
      return made
    }
    let isOpen: @Sendable () async throws -> Bool = { try await thread()?.isOpen == true }
    let transfers = TorBlobTransfers(
      newSender: { [newSender] in try await newSender(isolationKey) },
      urls: OnionBlobUrls(hosts: onionHosts, hostIndex: account.hostIndex),
      slots: account.places, foreground: foreground, hostIndex: account.hostIndex, isOpen: isOpen,
      inFlight: account.inFlight)
    let grants = WhistleBlobControl(
      whistleDid: whistleDid, isOpen: isOpen,
      target: { try await thread()?.organisation }, control: control,
      featureJudge: account.judge, needsTarget: !first.isMailbox)
    return BlobLane(
      grants: first.isMailbox ? KeptBlobs(grants: grants, keeps: leavesBlobs) : grants,
      uploads: transfers, downloads: transfers, mailbox: first.isMailbox)
  }

  public func grantsOf(mailboxDid: String) -> (any BlobGrants)? {
    KeptBlobs(
      grants: WhistleBlobControl(
        whistleDid: mailboxDid, isOpen: { true }, target: { nil }, control: control,
        featureJudge: accounts.withLock { $0[mailboxDid]?.judge } ?? BlobFeatureJudge(),
        needsTarget: false),
      keeps: leavesBlobs)
  }

  /// The isolation key of a mailbox's transfers.
  static func blobKey(of mailboxDid: String) -> String { "\(mailboxDid)/blob" }

  /// The accounts' places, onion hosts and judgements of `blob/1` go with the session, as the app
  /// lock or a logout ends it.
  public func clear() {
    accounts.withLock { $0.removeAll() }
  }
}

/// `control` for the accounts that may write: a held one's request goes nowhere.
private struct UnheldControl: WhistleControl {
  let control: any WhistleControl
  let isHeld: @Sendable (String) async -> Bool

  func request(
    whistleDid: String, type: String, requires: Set<MediatorFeature>, members: JSONObject,
    id: String?, timeout: Duration
  ) async throws -> ControlReply {
    if await isHeld(whistleDid) {
      return ControlReply(result: .notSent(.notConnected), connectionId: 0)
    }
    return try await control.request(
      whistleDid: whistleDid, type: type, requires: requires, members: members, id: id,
      timeout: timeout)
  }

  func authentications() -> AsyncStream<String> { control.authentications() }
}

/// A mailbox's grants, with no delete asked where the device `keeps` its blobs: it is answered as
/// done, so no queue asks again.
private struct KeptBlobs: BlobGrants {
  let grants: any BlobGrants
  let keeps: @Sendable () async -> Bool

  func requestUpload(ciphertextSize: Int64, transports: [BlobTransport]) async throws
    -> BlobControlResult<BlobUploadGrant>
  {
    try await grants.requestUpload(ciphertextSize: ciphertextSize, transports: transports)
  }

  func requestDownload(blobId: String, ciphertextSize: Int64, transports: [BlobTransport])
    async throws -> BlobControlResult<BlobDownloadGrant>
  {
    try await grants.requestDownload(
      blobId: blobId, ciphertextSize: ciphertextSize, transports: transports)
  }

  func delete(blobId: String) async throws -> BlobControlResult<Void> {
    if await keeps() { return .success(()) }
    return try await grants.delete(blobId: blobId)
  }
}
