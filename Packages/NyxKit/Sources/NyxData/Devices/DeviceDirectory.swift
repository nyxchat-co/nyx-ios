import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol

/// Who a DID belongs to, for an account that runs on several devices (navia's `docs/protocol.md`,
/// 2.7): nyx-android's `DeviceDirectory`.
///
/// Everything above the wire names the root, the DID a peer pinned for a chat. The directory maps
/// a device DID back to its root on the way in, and a root to the DIDs of its devices on the way
/// out. An account with one device has no list, so every DID is its own root and nothing here
/// changes what a caller sees.
public struct DeviceDirectory: Sendable {
  private let store: DeviceStore
  private let clock: any NyxClock
  private let log = NyxLog(.chat)

  public init(store: DeviceStore, clock: any NyxClock = SystemClock()) {
    self.store = store
    self.clock = clock
  }

  /// The root `did` is a device of, or `did` itself when no current list names it. A device the
  /// root removed has no root any more, and nor has one the mediator answered as closed, so what
  /// it sends comes from no known peer.
  public func rootOf(_ did: String) async throws -> String {
    guard let device = try await store.device(did), device.retiredAt == nil,
      try await !store.isClosed(did)
    else { return did }
    return device.rootDid
  }

  /// The DIDs of the linked devices `root`'s list names, oldest first. The root itself is always
  /// a device too and is not among them, and nor is one the mediator answered as closed.
  public func peerDevices(_ root: String) async throws -> [String] {
    let closed = try await store.closedDids()
    return try await store.devices(root: root).map(\.deviceDid).filter { !closed.contains($0) }
  }

  /// Each of `roots`, in order, followed by its live linked devices: the DIDs a copy has to go to.
  /// An account of one device answers with `roots` alone. A DID that two roots list is kept once,
  /// under the first, and a root asked about stays itself whoever's list names it: a list cannot
  /// claim another member of a group as its device.
  public func fanOut(_ roots: [String]) async throws -> [DeviceTarget] {
    let linked = Dictionary(grouping: try await store.devices(roots: roots), by: \.rootDid)
    var seen = Set<String>()
    let asked = Set(roots)
    let closed = try await store.closedDids()
    var targets: [DeviceTarget] = []
    for root in roots {
      let devices = (linked[root] ?? []).map(\.deviceDid)
        .filter { !asked.contains($0) && !closed.contains($0) }
      for did in [root] + devices where seen.insert(did).inserted {
        targets.append(DeviceTarget(did: did, root: root))
      }
    }
    return targets
  }

  /// The DID this device uses for our root `root`: its own device DID on a linked device, `root`
  /// on the main device.
  public func ourDeviceDid(_ root: String) async throws -> String {
    try await store.thisDevice(root: root) ?? root
  }

  /// The DID this device can speak as under our root `root`: `ourDeviceDid(_:)`, but nil on a
  /// linked device with none there, which holds no key of the root.
  public func speakingDid(_ root: String) async throws -> String? {
    if let own = try await store.thisDevice(root: root) { return own }
    return try await isMain() ? root : nil
  }

  /// Whether a linked device was ever listed under our root `root`.
  public func hadDevices(_ root: String) async throws -> Bool {
    try await store.hadDevices(root: root)
  }

  /// Our root this linked device made `did` under, once that root's own signed list names `did`:
  /// from then on the main device holds it. Nil on the main device.
  public func rootNaming(_ did: String) async throws -> String? {
    guard try await !isMain(),
      let row = try await store.thisDevices()
        .first(where: { $0.deviceDid.utf8.elementsEqual(did.utf8) }),
      let list = try await store.list(root: row.rootDid), list.own,
      DeviceListBlob.devices(of: list.blob).contains(where: { $0.utf8.elementsEqual(did.utf8) })
    else { return nil }
    return row.rootDid
  }

  /// Whether this device is the main one. An account with one device has it as its main device.
  public func isMain() async throws -> Bool {
    try await !store.ownDevices().contains { $0.main }
  }

  /// The tag of `root`'s list, the `dl` of a message sent to it, or nil when none is known.
  public func listTag(_ root: String) async throws -> String? {
    try await store.list(root: root)?.tag
  }

  /// The signed list of our own root `root`, as the main device signed it, or nil when it has none.
  public func ownList(_ root: String) async throws -> Data? {
    try await store.list(root: root).flatMap { $0.own ? $0.blob : nil }
  }

  /// Whether `did` is a root of this account. A linked device names its roots in its own device
  /// rows; the main device has none, and holds the signed list of each root it owns.
  public func isOwnRoot(_ did: String) async throws -> Bool {
    if try await store.thisDevices().contains(where: { $0.rootDid == did }) { return true }
    return try await store.list(root: did)?.own == true
  }

  /// The tag of the list of the root `did` belongs to, the `dl` of a message sent to `did`. Nil
  /// while a device of that root is marked closed, which asks the root for its list again.
  public func listTag(forPeer did: String) async throws -> String? {
    let root = try await rootOf(did)
    if try await store.hasClosed(root: root) { return nil }
    return try await listTag(root)
  }

  /// The spare bundle `peerDid` parked with our `ourDid`, taken out of the store, or nil when it
  /// parked none.
  public func takeSpare(ourDid: String, peerDid: String) async throws -> SpareInRecord? {
    try await store.takeSpareIn(peerDid: peerDid, ourDid: ourDid)
  }

  /// Whether `ourDid` and `peerDid` are the two ends of a link pair to another device of ours. A
  /// device that showed a link code takes the first frame from whichever DID the main device made,
  /// so a pair whose other end is not known yet takes any.
  public func isLinkPair(ourDid: String, peerDid: String) async throws -> Bool {
    try await store.expireCodes(
      now: clock.currentTimeMillis, validity: LinkCodec.validity.wholeMilliseconds)
    return try await store.ownDevices().contains {
      $0.linkOurDid == ourDid && ($0.linkPeerDid == peerDid || $0.linkPeerDid.isEmpty)
    }
  }

  /// Whether the list of `root` retired `did`, or the mediator answered it as closed.
  public func isRetired(_ did: String) async throws -> Bool {
    if try await store.device(did)?.retiredAt != nil { return true }
    return try await store.isClosed(did)
  }

  /// The mediator says `did` is closed. A linked device of a peer is left out until a list of its
  /// root is applied; our own devices are removed by our own list, and no list of a peer's would
  /// clear the mark.
  public func closed(_ did: String) async {
    do {
      guard let device = try await store.device(did), !device.thisDevice,
        device.ownerDeviceId == nil, device.rootDid != did,
        try await store.list(root: device.rootDid)?.own != true
      else { return }
      try await store.noteClosed(did)
    } catch {
      log.warning("A closed device was not noted: \(errorTypeName(error))")
    }
  }
}

/// A DID a copy is sent to, with the root of the chat it is a device of.
public struct DeviceTarget: Sendable, Hashable {
  public let did: String
  public let root: String
}

extension DeviceDirectory? {
  /// `DeviceDirectory.fanOut(_:)`, or `roots` themselves where there is no directory.
  func fanOut(_ roots: [String]) async throws -> [DeviceTarget] {
    if let self { return try await self.fanOut(roots) }
    return roots.map { DeviceTarget(did: $0, root: $0) }
  }

  func linkedOf(_ root: String) async throws -> [String] {
    if let self { return try await self.peerDevices(root) }
    return []
  }

  func rootOf(_ did: String) async throws -> String {
    if let self { return try await self.rootOf(did) }
    return did
  }

  func ourDeviceDid(_ root: String) async throws -> String {
    if let self { return try await self.ourDeviceDid(root) }
    return root
  }

  func speakingDid(_ root: String) async throws -> String? {
    if let self { return try await self.speakingDid(root) }
    return root
  }

  func hadDevices(_ root: String) async throws -> Bool {
    if let self { return try await self.hadDevices(root) }
    return false
  }
}
