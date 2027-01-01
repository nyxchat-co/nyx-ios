import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol

/// What the main device does for the linked devices with the lists of our roots: the book of the
/// lists it signs (navia's `docs/protocol.md`, 7.6): nyx-android's `OwnDeviceLists`.
///
/// For each of our roots, the linked devices of the account and the signed list that names them. A
/// linked device tells the main device the DID it minted under a root (`takeKeys`); the main
/// device signs the next version, owes each peer of that root the list as a quiet `devices` row,
/// and hands the linked devices their copy and the peers' spares. Removing a device (`withdraw`)
/// signs the next version without it and owes the peers that, quietly, the same way.
///
/// A root that moves to a new DID with `did-rebind` gets a fresh list under the new root
/// (`listFor`), and the devices follow it once the chat has moved (`moved`, `settle`). The move is
/// noted, so a device DID reported under the old root later is filed under the new one.
///
/// Only the main device calls this: it is the one device that holds the keys of the roots.
public struct OwnDeviceLists: RebindLists {
  /// Takes the spare `ourDid` holds from `peerDid`, with the identity key the ratchet pinned for
  /// it, so the book is tested without a ratchet.
  public typealias SpareSource =
    @Sendable (_ ourDid: String, _ peerDid: String) async throws ->
    SpareHandOver?

  /// Whether `did` is already in use on this device as a conversation DID.
  public typealias UsedLocally = @Sendable (_ did: String) async throws -> Bool

  private let store: DeviceStore
  private let roots: OwnRoots
  private let signer: any ListSigner
  private let outbox: SyncOutbox
  private let oweList:
    @Sendable (_ conversationId: String, _ recipient: String, _ body: DevicesBody) async throws ->
      Void
  private let release: @Sendable (_ conversationId: String, _ recipient: String) async -> Void
  private let spares: SpareSource
  private let usedLocally: UsedLocally
  private let forgetDevice: @Sendable (String) async throws -> Void
  private let rings: RingTokenSync?
  private let clock: any NyxClock
  private let log = NyxLog(.chat)

  public init(
    store: DeviceStore, roots: OwnRoots, signer: any ListSigner, outbox: SyncOutbox,
    oweList: @escaping @Sendable (String, String, DevicesBody) async throws -> Void,
    spares: @escaping SpareSource, usedLocally: @escaping UsedLocally,
    forgetDevice: @escaping @Sendable (String) async throws -> Void,
    release: @escaping @Sendable (String, String) async -> Void = { _, _ in },
    rings: RingTokenSync? = nil, clock: any NyxClock = SystemClock()
  ) {
    self.rings = rings
    self.release = release
    self.store = store
    self.roots = roots
    self.signer = signer
    self.outbox = outbox
    self.oweList = oweList
    self.spares = spares
    self.usedLocally = usedLocally
    self.forgetDevice = forgetDevice
    self.clock = clock
  }

  /// The most moves of one root that are followed from a report.
  static let maxMoves = 32

  /// Takes what the linked device `device` reports of the DID it minted under `keys.root`: the DID
  /// is filed, the list is signed anew, the peers named by the bundles are owed it, and the device
  /// gets its copy with the spares. A root that has moved since is followed.
  ///
  /// The peers' copy is quiet, so linking wakes no contact: a row goes behind the next frame to its
  /// peer, when a linked device asks for the chat (`announce`), or behind a live message of that
  /// peer (`StaleListRelay`).
  public func takeKeys(from device: OwnDeviceRecord, _ keys: DeviceKeys) async throws {
    guard let chat = try await chat(of: keys.root) else {
      log.debug("Device keys for a root that no chat has dropped")
      return
    }
    let root = chat.root
    let known = try await store.device(keys.did)
    var list = try await store.list(root: root).flatMap { $0.own ? $0 : nil }
    if known == nil {
      let linked = try await store.linkedDevices(of: root)
      if try await usedLocally(keys.did) || linked.count >= LinkRules.maxLinked {
        log.debug("Device keys refused: the DID is in use or the list is full")
        return
      }
      try await store.putThisDevice(
        DeviceRecord(rootDid: root, deviceDid: keys.did, ik: keys.ik, ownerDeviceId: device.id))
    } else if known?.rootDid != root || known?.ownerDeviceId != device.id {
      log.debug("Device keys refused: the DID belongs to another")
      return
    }
    // The list names it: signed now for a DID filed here, and also for one that an earlier run
    // filed and stopped before it could sign
    let named = list.map { DeviceListBlob.devices(of: $0.blob) } ?? []
    if known?.retiredAt == nil, !named.contains(where: { KotlinText.equals($0, keys.did) }) {
      guard let signed = try await sign(root: root) else { return }
      list = signed
      var handed: [SpareHandOver] = []
      for peer in chat.peers {
        if let spare = try await spares(chat.root, peer) { handed.append(spare) }
      }
      await outbox.queueFor(
        deviceId: device.id,
        items: LinkItems.lists(
          chunked: OwnLists(lists: [OwnList(root: root, blob: signed.blob)], spares: handed)))
    }
    guard let blob = list?.blob else { return }
    for bundle in keys.bundles where chat.peers.contains(bundle.peer) {
      for recipient in try await recipients(of: [bundle.peer]) {
        try await oweList(
          chat.conversationId, recipient,
          DevicesBody(list: blob, bundles: [.init(owner: keys.did, spare: bundle.spare)]))
      }
    }
  }

  /// Signs the next version of the lists without the devices of `ownDeviceId`, and owes each peer
  /// of those roots the new list, and below Maximum sends it at once so a contact stops writing to
  /// the removed device. The device's rows are retired, so no frame of it is
  /// taken again. The roots that changed are returned.
  @discardableResult
  public func withdraw(ownDeviceId: String) async throws -> [String] {
    let gone = try await store.devices(ownedBy: ownDeviceId)
    var changed: [String] = []
    for row in gone {
      // Before the row is retired: a run that stops in between finds it and forgets it again
      try await forgetDevice(row.deviceDid)
      try await store.retire(row.deviceDid, now: clock.currentTimeMillis)
      // A frame of it taken between the two would have pinned it anew
      try await forgetDevice(row.deviceDid)
      guard let list = try await sign(root: row.rootDid) else { continue }
      changed.append(row.rootDid)
      guard let chat = try await roots.of(row.rootDid) else { continue }
      for recipient in try await recipients(of: chat.peers) {
        try await oweList(
          chat.conversationId, recipient, DevicesBody(list: list.blob, bundles: []))
        await release(chat.conversationId, recipient)
      }
    }
    for device in try await store.ownDevices() where device.id != ownDeviceId {
      var lists: [OwnList] = []
      for root in changed {
        if let list = try await store.list(root: root), list.own {
          lists.append(OwnList(root: root, blob: list.blob))
        }
      }
      if !lists.isEmpty {
        await outbox.queueFor(
          deviceId: device.id, items: LinkItems.lists(chunked: OwnLists(lists: lists, spares: [])))
      }
    }
    return changed
  }

  /// The list that goes with the `did-rebind` from `old` to `new`. The new root has no list yet,
  /// so it starts at a version of its own, which also keeps the old and the new root from being
  /// matched by number. Signed once and kept: every repeat of the rebind carries the same bytes.
  public func listFor(old: String, new: String) async throws -> Data? {
    if let list = try await store.list(root: new), list.own { return list.blob }
    let linked = try await store.linkedDevices(of: old).map { (did: $0.deviceDid, ik: $0.ik) }
    if linked.isEmpty { return nil }
    guard let version = ListVersions.next(after: nil) else { return nil }
    let signed = try await signer.sign(root: new, version: version, devices: linked)
    try await store.putList(
      DeviceListRecord(
        rootDid: new, own: true, version: Int64(version), tag: signed.tag, blob: signed.blob))
    return signed.blob
  }

  public func moved(old: String, new: String) async throws {
    if try await !store.ownDevices().isEmpty {
      try await store.noteMovedRoot(from: old, to: new)
      await rings?.forgetGiven(movedRoot: new)
    }
    let list = try await store.list(root: new).flatMap { $0.own ? $0 : nil }
    // With no list under `new`, a device reported while the answer was awaited still follows
    let filed = try await store.linkedDevices(of: old)
    guard list != nil || !filed.isEmpty else { return }
    try await store.moveRoot(from: old, to: new)
    if let list { await queueToOwnDevices(root: new, blob: list.blob) }
  }

  public func settle(new: String) async throws {
    // What `moved` forgot is queued again here, outside the transaction of the move
    await rings?.give(flush: false)
    let linked = try await store.linkedDevices(of: new)
    let list = try await store.list(root: new).flatMap { $0.own ? $0 : nil }
    let named = list.map { DeviceListBlob.devices(of: $0.blob) } ?? []
    let unnamed = linked.contains { device in
      !named.contains { KotlinText.equals($0, device.deviceDid) }
    }
    guard unnamed, let signed = try await sign(root: new) else { return }
    await queueToOwnDevices(root: new, blob: signed.blob)
    guard let chat = try await roots.of(new) else { return }
    for recipient in try await recipients(of: chat.peers) {
      try await oweList(
        chat.conversationId, recipient, DevicesBody(list: signed.blob, bundles: []))
    }
  }

  private func queueToOwnDevices(root: String, blob: Data) async {
    for device in (try? await store.ownDevices()) ?? [] {
      await outbox.queueFor(
        deviceId: device.id,
        items: LinkItems.lists(
          chunked: OwnLists(lists: [OwnList(root: root, blob: blob)], spares: [])),
        send: .later)
    }
  }

  /// The chat of `root`, or of the root it has moved to since.
  private func chat(of root: String) async throws -> OwnRootChat? {
    var current = root
    for _ in 0...Self.maxMoves {
      if let chat = try await roots.of(current) { return chat }
      guard let next = try await store.movedRoot(from: current) else { return nil }
      current = next
    }
    return nil
  }

  public func dropped(new: String) async throws {
    if let list = try await store.list(root: new), list.own {
      try await store.deleteList(root: new)
    }
  }

  /// Each of `peers` and its live linked devices: a `devices` row is owed to every one of them
  /// (navia's `docs/protocol.md`, 7.6), or the peer's linked device refuses our device's first
  /// frame.
  private func recipients(of peers: [String]) async throws -> [String] {
    try await DeviceDirectory(store: store).fanOut(peers).map(\.did)
  }

  private func sign(root: String) async throws -> DeviceListRecord? {
    let linked = try await store.linkedDevices(of: root).map { (did: $0.deviceDid, ik: $0.ik) }
    let last = try await store.list(root: root).flatMap { $0.own ? $0.version : nil }
    guard let version = ListVersions.next(after: last) else {
      log.warning("A list version ran out of range")
      return nil
    }
    let signed = try await signer.sign(root: root, version: version, devices: linked)
    let record = DeviceListRecord(
      rootDid: root, own: true, version: Int64(version), tag: signed.tag, blob: signed.blob)
    try await store.putList(record)
    return record
  }
}
