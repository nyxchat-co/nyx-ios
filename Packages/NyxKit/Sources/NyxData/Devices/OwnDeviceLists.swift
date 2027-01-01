import Foundation
@preconcurrency import Navia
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
/// noted, so a device DID reported under the old root later is filed under the new one. No device
/// follows from a root that is no mailbox onto a mailbox: it has no DID in the chat from then on.
///
/// The closings a device signs go with its DIDs (`DeviceClosings`).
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

  /// Whether `did` is a mailbox of ours. A store that cannot be read throws.
  public typealias IsMailbox = @Sendable (_ did: String) async throws -> Bool

  private let store: DeviceStore
  private let roots: OwnRoots
  private let signer: any ListSigner
  private let outbox: SyncOutbox
  private let oweList:
    @Sendable (
      _ conversationId: String, _ recipient: String, _ body: DevicesBody, _ removal: Int
    ) async throws -> Void
  private let spares: SpareSource
  private let usedLocally: UsedLocally
  private let forgetDevice: @Sendable (String) async throws -> Void
  private let rings: RingTokenSync?
  private let isMailbox: IsMailbox
  private let closings: any KeyClosings
  private let isMaximum: @Sendable () -> Bool
  private let transaction: any DatabaseTransactionRunner
  private let clock: any NyxClock
  private let log = NyxLog(.chat)

  public init(
    store: DeviceStore, roots: OwnRoots, signer: any ListSigner, outbox: SyncOutbox,
    oweList: @escaping @Sendable (String, String, DevicesBody, Int) async throws -> Void,
    spares: @escaping SpareSource, usedLocally: @escaping UsedLocally,
    forgetDevice: @escaping @Sendable (String) async throws -> Void,
    isMailbox: @escaping IsMailbox, isMaximum: @escaping @Sendable () -> Bool,
    transaction: any DatabaseTransactionRunner,
    rings: RingTokenSync? = nil, closings: any KeyClosings = NoKeyClosings(),
    clock: any NyxClock = SystemClock()
  ) {
    self.closings = closings
    self.rings = rings
    self.store = store
    self.roots = roots
    self.signer = signer
    self.outbox = outbox
    self.oweList = oweList
    self.spares = spares
    self.usedLocally = usedLocally
    self.forgetDevice = forgetDevice
    self.isMailbox = isMailbox
    self.isMaximum = isMaximum
    self.transaction = transaction
    self.clock = clock
  }

  /// Whether `device` may be told of `root`. A device whose pair is no mailbox is told nothing of a
  /// root that is one; a pair that cannot be read counts as no mailbox.
  static func hears(
    _ device: OwnDeviceRecord, of root: String, isMailbox: IsMailbox
  ) async throws -> Bool {
    guard try await isMailbox(root) else { return true }
    return (try? await isMailbox(device.linkOurDid)) == true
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
    try await takeKeys(from: device, keys, atOnce: true)
  }

  /// Takes the reports that were kept and may be taken now; one whose chat or device is gone is
  /// dropped.
  public func takeHeld() async throws {
    for held in try await store.heldKeys() {
      let device = try await store.ownDevices().first {
        $0.id.utf8.elementsEqual(held.ownDeviceId.utf8)
      }
      let chat = try await chat(of: held.root)
      if device != nil, let chat, try await waitsForItsMove(chat.root) { continue }
      if let device, let item = try? JSONObject(parsing: held.item),
        let keys = SyncItem.decode(item).flatMap(LinkItems.deviceKeys(of:))
      {
        // Not sent at once: timed with a move, the answer would be tied to it
        try await takeKeys(from: device, keys, atOnce: false)
      }
      try await store.dropHeldKeys(
        root: held.root, ownDeviceId: held.ownDeviceId, item: held.item)
    }
  }

  private func waitsForItsMove(_ root: String) async throws -> Bool {
    guard isMaximum() else { return false }
    return try await !isMailbox(root)
  }

  private func takeKeys(from device: OwnDeviceRecord, _ keys: DeviceKeys, atOnce: Bool)
    async throws
  {
    guard let chat = try await chat(of: keys.root) else {
      log.debug("Device keys for a root that no chat has dropped")
      return
    }
    // Where the root is now: the device reports the one it holds, which may have moved since
    let root = chat.root
    // Only a mailbox is kept for the move. A DID that is none, made below Maximum, is taken as it
    // comes: filed under the root as it stands, and left behind when that moves onto one
    if keys.mailbox, try await waitsForItsMove(root) {
      guard let item = LinkItems.deviceKeys(keys).encoded().serialized() else { return }
      try await store.holdKeys(root: keys.root, ownDeviceId: device.id, item: item)
      return
    }
    guard try await Self.hears(device, of: root, isMailbox: isMailbox) else {
      log.debug("Device keys refused: the pair is no mailbox and the root is one")
      return
    }
    let known = try await store.device(keys.did)
    var list = try await store.list(root: root).flatMap { $0.own ? $0 : nil }
    if known == nil {
      let linked = try await store.linkedDevices(of: root)
      if try await usedLocally(keys.did) || linked.count >= LinkRules.maxLinked {
        log.debug("Device keys refused: the DID is in use or the list is full")
        return
      }
    } else if known?.rootDid != root || known?.ownerDeviceId != device.id {
      log.debug("Device keys refused: the DID belongs to another")
      return
    }
    guard try await closings.admits(ownDeviceId: device.id, keys) else {
      log.debug("Device keys refused: no closing for the DID")
      return
    }
    if known == nil {
      try await store.putThisDevice(
        DeviceRecord(rootDid: root, deviceDid: keys.did, ik: keys.ik, ownerDeviceId: device.id))
    }
    try await closings.keep(ownDeviceId: device.id, root: root, keys)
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
          chunked: OwnLists(lists: [OwnList(root: root, blob: signed.blob)], spares: handed)),
        send: atOnce ? .now : .swept)
    }
    guard let blob = list?.blob else { return }
    for bundle in keys.bundles where chat.peers.contains(bundle.peer) {
      for recipient in try await recipients(of: [bundle.peer]) {
        try await oweList(
          chat.conversationId, recipient,
          DevicesBody(list: blob, bundles: [.init(owner: keys.did, spare: bundle.spare)]),
          RemovalTelling.none)
      }
    }
  }

  /// Signs the next version of the lists without the devices of `ownDeviceId`, and owes each peer
  /// of those roots the new list. Nothing is sent from here: the row goes behind the next frame to
  /// that peer, as at linking, or with `atOnce` on the next pass of the outbox. The device's rows
  /// are retired, so no frame of it is taken again. The roots that changed are returned. With
  /// `held` the caller is inside a transaction, and what the other devices of ours are owed waits
  /// for `sendWithdrawn`.
  @discardableResult
  public func withdraw(
    ownDeviceId: String, atOnce: Bool = false, held: Bool = false
  ) async throws -> [String] {
    let telling = atOnce ? RemovalTelling.atOnce : RemovalTelling.quiet
    // Retired rows too: a removal that ended part way left them out of the table's list but maybe
    // not out of the signed one
    let gone = try await store.everyDevice(ownedBy: ownDeviceId)
    var changed: [String] = []
    for row in gone {
      // Before the row is retired: a run that stops in between finds it and forgets it again
      try await forgetDevice(row.deviceDid)
      try await store.retire(row.deviceDid, now: clock.currentTimeMillis)
      // A frame of it taken between the two would have pinned it anew
      try await forgetDevice(row.deviceDid)
      // A root with no chat is told to nobody, and its keys may be gone: it is not signed
      guard let chat = try await roots.of(row.rootDid),
        let list = try await sign(root: row.rootDid)
      else { continue }
      changed.append(row.rootDid)
      for recipient in try await recipients(of: chat.peers) {
        try await oweList(
          chat.conversationId, recipient, DevicesBody(list: list.blob, bundles: []), telling)
      }
    }
    for device in try await store.ownDevices() where device.id != ownDeviceId {
      var lists: [OwnList] = []
      for root in changed {
        guard try await Self.hears(device, of: root, isMailbox: isMailbox) else { continue }
        if let list = try await store.list(root: root), list.own {
          lists.append(OwnList(root: root, blob: list.blob))
        }
      }
      if !lists.isEmpty {
        // At Maximum a send would write the other pairs right behind the one that went
        await outbox.queueFor(
          deviceId: device.id, items: LinkItems.lists(chunked: OwnLists(lists: lists, spares: [])),
          send: held || isMaximum() ? .later : .unasked)
      }
    }
    return changed
  }

  /// Sends what a removal held for the other devices of ours; at Maximum it waits on.
  public func sendWithdrawn() async {
    if !isMaximum() { await outbox.flush(.unaskedLinking) }
  }

  /// The list that goes with the `did-rebind` from `old` to `new`. The new root has no list yet,
  /// so it starts at a version of its own, which also keeps the old and the new root from being
  /// matched by number. Signed once and kept: every repeat of the rebind carries the same bytes,
  /// until the devices it names are no longer the ones there are.
  public func listFor(old: String, new: String) async throws -> Data? {
    let kept = try await store.list(root: new).flatMap { $0.own ? $0 : nil }
    // Under `new` already: what a device has reported for it, or all of them once the chat moved
    var linked = try await staysBehind(old, new) ? [] : store.linkedDevices(of: old)
    for device in try await store.linkedDevices(of: new)
    where !linked.contains(where: { KotlinText.equals($0.deviceDid, device.deviceDid) }) {
      linked.append(device)
    }
    if let kept {
      if Self.names(kept, linked) { return kept.blob }
      // The contact may have the one before, and takes no second rebind: `settle` owes it this one
      try await store.noteResigned(root: new)
    } else if linked.isEmpty {
      return nil
    }
    return try await sign(root: new, linked: linked)?.blob
  }

  /// Whether the linked devices of `old` stay behind at a move to `new`.
  private func staysBehind(_ old: String, _ new: String) async throws -> Bool {
    guard try await isMailbox(new) else { return false }
    return try await !isMailbox(old)
  }

  public func moved(old: String, new: String) async throws {
    let behind = try await staysBehind(old, new)
    let left = behind ? try await listWithoutDevices(old) : nil
    // Read ahead of the write: those the new root is not told to
    var deaf: Set<String> = []
    for device in try await store.ownDevices() {
      if try await !Self.hears(device, of: new, isMailbox: isMailbox) { deaf.insert(device.id) }
    }
    // The notice is owed by the write that moves them
    try await transaction {
      let lists = try await follow(old: old, new: new, behind: behind, left: left)
      if lists.isEmpty { return }
      for device in try await store.ownDevices() {
        let heard =
          deaf.contains(device.id)
          ? lists.filter { !$0.root.utf8.elementsEqual(new.utf8) } : lists
        if heard.isEmpty { continue }
        guard
          await outbox.queueFor(
            deviceId: device.id,
            items: LinkItems.lists(chunked: OwnLists(lists: heard, spares: [])), send: .swept)
        else { throw ListNotQueued() }
      }
    }
  }

  public func sendMoved() async throws {
    // At Maximum it waits for its pair's own link: sent behind the move, it would be tied to it
    if !isMaximum() { await outbox.flush(.linking) }
    try await takeHeld()
  }

  private struct ListNotQueued: Error {}

  /// Takes the devices and the list of `old` to `new`; the lists the other devices of ours are to
  /// get.
  private func follow(old: String, new: String, behind: Bool, left: OwnList?) async throws
    -> [OwnList]
  {
    if try await !store.ownDevices().isEmpty {
      try await store.noteMovedRoot(from: old, to: new)
      await rings?.forgetGiven(movedRoot: new)
    }
    // The closings go where the device rows go; those of devices that stay behind keep the socket
    // they have
    if !behind { try await closings.follow(old: old, new: new) }
    let list = try await store.list(root: new).flatMap { $0.own ? $0 : nil }
    // With no list under `new`, a device reported while the answer was awaited still follows
    let filed = try await store.linkedDevices(of: old)
    guard list != nil || !filed.isEmpty else { return [] }
    var lists: [OwnList] = []
    if behind {
      // Retired where they are: a report that names one again is refused, and no list under `new`
      // ever does
      for device in filed {
        try await store.retire(device.deviceDid, now: clock.currentTimeMillis)
      }
      if !filed.isEmpty, let left { lists.append(left) }
      try await store.deleteList(root: old)
    } else {
      try await store.moveRoot(from: old, to: new)
    }
    // Settled after this write, by a later session if this one ends first
    try await store.noteUnsettled(root: new)
    // A list of the new root that names none of our devices is nothing to them
    if let list, try await !store.linkedDevices(of: new).isEmpty {
      lists.append(OwnList(root: new, blob: list.blob))
    }
    return lists
  }

  /// The list of `root` naming none of our devices, which tells a linked device that its DID there
  /// is over; nil where no list was signed before, or the key to sign one is gone.
  private func listWithoutDevices(_ root: String) async throws -> OwnList? {
    guard let held = try await store.list(root: root), held.own,
      try await !store.linkedDevices(of: root).isEmpty,
      let version = ListVersions.next(after: held.version)
    else { return nil }
    do {
      let signed = try await signer.sign(root: root, version: version, devices: [])
      return OwnList(root: root, blob: signed.blob)
    } catch let error as DidCommError {
      log.warning("The list of a root left behind was not signed: \(errorTypeName(error))")
      return nil
    }
  }

  /// A device reported between the list of a move and its answer is filed and not named yet; one
  /// removed since is still named. Either is signed anew, and the contacts are owed it, as they are
  /// one `listFor` signed again.
  public func settle(new: String) async throws {
    // What `moved` forgot is queued again here, outside the transaction of the move
    await rings?.give(flush: false, ofMove: true)
    try await signAndOwe(new)
    try await store.forgetUnsettled(root: new)
  }

  public func settleLeft() async throws {
    for root in try await store.unsettledRoots().sorted() {
      do {
        try await settle(new: root)
      } catch {
        log.warning("The list of a moved root was not signed: \(errorTypeName(error))")
      }
    }
  }

  private func signAndOwe(_ new: String) async throws {
    let linked = try await store.linkedDevices(of: new)
    var list = try await store.list(root: new).flatMap { $0.own ? $0 : nil }
    if list == nil && linked.isEmpty { return }
    if let held = list, Self.names(held, linked) {
      guard try await store.isResigned(root: new) else { return }
    } else {
      // Before the list is stored: one stored and not told yet would read as told
      try await store.noteResigned(root: new)
      guard let signed = try await sign(root: new) else { return }
      list = signed
      if !linked.isEmpty { await queueToOwnDevices(root: new, blob: signed.blob) }
    }
    if let blob = list?.blob, let chat = try await roots.of(new) {
      for recipient in try await recipients(of: chat.peers) {
        try await oweList(
          chat.conversationId, recipient, DevicesBody(list: blob, bundles: []), RemovalTelling.none)
      }
    }
    try await store.forgetResigned(root: new)
  }

  /// Whether `list` names `linked`, no more and no less.
  private static func names(_ list: DeviceListRecord, _ linked: [DeviceRecord]) -> Bool {
    let named = DeviceListBlob.devices(of: list.blob)
    return named.count == linked.count
      && linked.allSatisfy { device in
        named.contains { KotlinText.equals($0, device.deviceDid) }
      }
  }

  private func queueToOwnDevices(root: String, blob: Data) async {
    for device in (try? await store.ownDevices()) ?? [] {
      guard (try? await Self.hears(device, of: root, isMailbox: isMailbox)) == true else {
        continue
      }
      await outbox.queueFor(
        deviceId: device.id,
        items: LinkItems.lists(
          chunked: OwnLists(lists: [OwnList(root: root, blob: blob)], spares: [])),
        send: .swept)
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
    try await store.forgetResigned(root: new)
  }

  /// Each of `peers` and its live linked devices: a `devices` row is owed to every one of them
  /// (navia's `docs/protocol.md`, 7.6), or the peer's linked device refuses our device's first
  /// frame.
  private func recipients(of peers: [String]) async throws -> [String] {
    try await DeviceDirectory(store: store).fanOut(peers).map(\.did)
  }

  /// Signs the next version of the list of `root`, over `linked` when it is given and over the
  /// devices filed under it otherwise.
  private func sign(root: String, linked: [DeviceRecord]? = nil) async throws
    -> DeviceListRecord?
  {
    var devices = linked ?? []
    if linked == nil { devices = try await store.linkedDevices(of: root) }
    let last = try await store.list(root: root).flatMap { $0.own ? $0.version : nil }
    guard let version = ListVersions.next(after: last) else {
      log.warning("A list version ran out of range")
      return nil
    }
    let signed = try await signer.sign(
      root: root, version: version, devices: devices.map { (did: $0.deviceDid, ik: $0.ik) })
    let record = DeviceListRecord(
      rootDid: root, own: true, version: Int64(version), tag: signed.tag, blob: signed.blob)
    try await store.putList(record)
    return record
  }
}
