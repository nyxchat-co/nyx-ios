import Foundation
import NyxFoundation
import NyxNavia
import NyxPersistence
import NyxProtocol

/// What `DeviceListIntake.apply(_:ourDid:)` did with a signed list.
public enum DeviceListIntakeOutcome: Sendable, Hashable {
  /// The list is stored, its keys pinned; `removed` are the devices it dropped, whose sessions are
  /// gone.
  case applied(removed: [String])
  /// The stored list of the root is the same or newer.
  case unchanged
  /// The root is not a peer of ours, the signature does not verify, or a device of the list is
  /// used elsewhere or retired.
  case refused
}

/// Takes a peer root's signed device list into the directory (navia's `docs/protocol.md`, 7.6): the
/// one place a list is checked, whether it arrives in a `devices` frame or in band with the first
/// pre-key message of a linked device.
///
/// A list is applied only when its root is a peer of ours, Navia verifies its signature under that
/// root's key, its version is higher than the stored one, and every device DID is unused here and
/// not retired under the root. It then pins each device's identity key from the list, not from
/// first use, and drops the sessions of a device the list removed. It shows no event and sends
/// nothing.
public struct DeviceListIntake: Sendable {
  /// Checks `blob` against the key of the root DID: `NaviaManager.verifyDeviceListIfOpen`.
  public typealias Verify = @Sendable (Data, String) async throws -> VerifiedDevices

  private let store: DeviceStore
  private let ratchet: RatchetStore
  private let peers: any RatchetPeerDirectory
  private let verify: Verify
  private let clock: any NyxClock
  private let onApplied: @Sendable () async -> Void

  public init(
    store: DeviceStore, ratchet: RatchetStore, peers: any RatchetPeerDirectory,
    verify: @escaping Verify, clock: any NyxClock = SystemClock(),
    onApplied: @escaping @Sendable () async -> Void = {}
  ) {
    self.onApplied = onApplied
    self.store = store
    self.ratchet = ratchet
    self.peers = peers
    self.verify = verify
    self.clock = clock
  }

  /// Applies the list `blob` that reached `ourDid`, our DID in the chat of its root. A frame that
  /// names its sender passes `expectedRoot`: a list of another root is refused. A list that came in
  /// band passes the DID of the device it came from as `vouchedBy`.
  ///
  /// The list, the retired devices' sessions and the pinned keys are written in one transaction.
  ///
  /// - Throws: `CancellationError`, `NaviaClosedError` and what the stores throw; a list that fails
  ///   the checks is `.refused`, not thrown. A list that could not be checked says nothing of it.
  public func apply(
    _ blob: Data, ourDid: String, expectedRoot: String? = nil, vouchedBy: String? = nil
  ) async throws -> DeviceListIntakeOutcome {
    guard let root = DeviceListBlob.rootDid(of: blob), expectedRoot.map({ $0 == root }) ?? true,
      try await peers.isKnownPeer(ourDid: ourDid, peerDid: root)
    else { return .refused }
    let verified: VerifiedDevices
    do {
      verified = try await verify(blob, root)
    } catch is CancellationError {
      throw CancellationError()
    } catch let closed as NaviaClosedError {
      throw closed
    } catch {
      Diag.event(.deviceListRefused, (.reason, 0))
      return .refused
    }
    for device in verified.devices where try await peers.usesDid(device.did) {
      Diag.event(.deviceListRefused, (.reason, 1))
      return .refused
    }

    let list = DeviceListRecord(
      rootDid: root, own: false, version: Int64(verified.version), tag: verified.tag, blob: blob)
    let rows = verified.devices.map {
      DeviceRecord(rootDid: root, deviceDid: $0.did, ik: $0.ik)
    }
    switch try await store.apply(
      list, devices: rows, now: clock.currentTimeMillis, ourDid: ourDid, vouchedBy: vouchedBy)
    {
    case .notNewer:
      // The root itself sent the list we hold: what it says of its devices stands
      if expectedRoot != nil, try await store.list(root: root)?.version == list.version {
        try await store.forgetClosed(root: root)
      }
      return .unchanged
    case .refused:
      Diag.event(.deviceListRefused, (.reason, 1))
      return .refused
    case .applied(let removed):
      try await store.forgetClosed(root: root)
      await onApplied()
      return .applied(removed: removed)
    }
  }

  /// Starts a new list generation of `root` (navia's `docs/protocol.md`, 7.6), run in the
  /// transaction that swaps the root's pinned identity key: the stored list, its version and the
  /// spares of the pair are forgotten, and `blob`, the `devices` member of the accepted `init`, is
  /// applied with no version floor. A device of it that the root retired is left out; a list that
  /// is missing, does not verify under `root`, or names a device in use elsewhere or under another
  /// root leaves the root with no linked device. A device of the old list that the new one does
  /// not name is retired and its sessions are dropped; one it names keeps its sessions.
  ///
  /// - Returns: the devices that were retired.
  @discardableResult
  public func startGeneration(ourDid: String, root: String, blob: Data?) async throws -> [String] {
    var list: DeviceListRecord?
    var rows: [DeviceRecord] = []
    var listed: [ListedDevice] = []
    if let blob, DeviceListBlob.rootDid(of: blob) == root,
      let verified = try await verifiedList(blob, root: root)
    {
      list = DeviceListRecord(
        rootDid: root, own: false, version: Int64(verified.version), tag: verified.tag, blob: blob)
      listed = verified.devices
      rows = verified.devices.map { DeviceRecord(rootDid: root, deviceDid: $0.did, ik: $0.ik) }
    }
    if list != nil, try await generationRefuses(listed, root: root) {
      list = nil
      rows = []
      listed = []
    }
    // A retired device is left out of the list, not a reason to refuse it
    var keptRows: [DeviceRecord] = []
    for (device, row) in zip(listed, rows) {
      if try await store.device(device.did)?.retiredAt != nil { continue }
      keptRows.append(row)
    }
    let removed = try await store.startGeneration(
      root: root, ourDid: ourDid, list: list, devices: keptRows, now: clock.currentTimeMillis)
    try await store.forgetClosed(root: root)
    if list != nil { await onApplied() }
    return removed
  }

  /// Whether a device of a generation's list is in use elsewhere or filed under another root.
  private func generationRefuses(_ devices: [ListedDevice], root: String) async throws -> Bool {
    for device in devices {
      if try await peers.usesDid(device.did) { return true }
      if let held = try await store.device(device.did), held.rootDid != root { return true }
    }
    return false
  }

  private func verifiedList(_ blob: Data, root: String) async throws -> VerifiedDevices? {
    do {
      return try await verify(blob, root)
    } catch is CancellationError {
      throw CancellationError()
    } catch let closed as NaviaClosedError {
      throw closed
    } catch {
      return nil
    }
  }

  /// The root `oldRoot` moved to `newRoot` with `did-rebind` (navia's `docs/protocol.md`, 7.6), and
  /// `list` is the list signed under `newRoot` that came with it, if any. The list of `oldRoot` is
  /// retired and its devices follow `newRoot`; those that the list does not name, all of them when
  /// there is none or it is refused, are retired for good.
  public func applyRebound(ourDid: String, oldRoot: String, newRoot: String, list: Data?)
    async throws
  {
    try await store.moveRoot(from: oldRoot, to: newRoot)
    var followed = false
    if let list, DeviceListBlob.rootDid(of: list) == newRoot {
      followed = try await apply(list, ourDid: ourDid) != .refused
    }
    if !followed {
      for device in try await store.linkedDevices(of: newRoot) {
        try await store.retire(device.deviceDid, now: clock.currentTimeMillis)
        try await ratchet.deletePairsWith(peerDid: device.deviceDid)
      }
    }
    // The new root is one the linked devices hold no ring token for, whether a list came or not
    await onApplied()
  }
}
