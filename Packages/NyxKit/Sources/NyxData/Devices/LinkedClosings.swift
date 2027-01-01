import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol

/// A linked device's answer to `closings-want` (navia's `docs/protocol.md`, 7.7): the closing of
/// its account DID, of its link DID of this pair and of every DID it minted under a root
/// (nyx-android's `LinkedClosings`). It only queues, so the answer leaves behind another frame or at
/// the next connect, and at Maximum on the rules of a report of this device's keys.
public struct LinkedClosings: Sendable {
  private let store: DeviceStore
  private let queue: SyncStore
  private let accountDid: @Sendable () async throws -> String?
  private let closer: any Closer
  private let outbox: SyncOutbox

  public init(
    store: DeviceStore, queue: SyncStore,
    accountDid: @escaping @Sendable () async throws -> String?, closer: any Closer,
    outbox: SyncOutbox
  ) {
    self.store = store
    self.queue = queue
    self.accountDid = accountDid
    self.closer = closer
    self.outbox = outbox
  }

  public func answer(from device: OwnDeviceRecord) async throws {
    guard device.main else { return }
    // Before the answer: once the main device holds a closing of ours it refuses a report without
    // one
    try await closeWaitingReports(device.id)
    // An answer that still waits is enough: a DID minted since it was made is asked for again
    if try await queue.queued(
      deviceId: device.id, kind: SyncKind.closings.rawValue, conversationId: nil) != nil
    {
      return
    }
    var account: Data?
    if let did = try await accountDid() { account = try await closer.sign(did) }
    let link = try await closer.sign(device.linkOurDid)
    var seen = Set<CodeUnitKey>()
    var rows: [Data] = []
    for made in try await store.thisDevices() where seen.insert(CodeUnitKey(made.deviceDid)).inserted
    {
      if let closing = try await closer.sign(made.deviceDid) { rows.append(closing) }
    }
    var first = 0
    repeat {
      let part = Array(rows[first..<min(first + LinkItems.maxClosings, rows.count)])
      await outbox.queueLinking(
        LinkItems.closings(DidClosings(account: account, link: link, rows: part)), send: .later)
      first += LinkItems.maxClosings
    } while first < rows.count
  }

  /// A report that waits since before this version carries no closing; it is given one where it is
  /// queued.
  private func closeWaitingReports(_ ownDeviceId: String) async throws {
    for row in try await queue.pending(deviceId: ownDeviceId, conversationId: nil)
    where row.kind == SyncKind.deviceKeys.rawValue {
      guard let id = row.id, let body = try? JSONObject(parsing: row.body),
        let item = SyncItem.decode(body), let keys = LinkItems.deviceKeys(of: item),
        keys.close == nil, let closing = try await closer.sign(keys.did),
        // The one member is added: what is kept with the row here stays
        let text = LinkItems.withClosing(body, closing).serialized()
      else { continue }
      try await queue.rewrite(id: id, body: text)
    }
  }
}
