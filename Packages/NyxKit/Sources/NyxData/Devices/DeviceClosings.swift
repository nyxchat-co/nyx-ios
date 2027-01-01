import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol

/// What the book of lists asks of the closings before it files a DID of a linked device, and tells
/// them when a root of ours moves.
public protocol KeyClosings: Sendable {
  /// Whether `keys` of the linked device may be filed: a device that has given one closing gives
  /// one with every DID.
  func admits(ownDeviceId: String, _ keys: DeviceKeys) async throws -> Bool
  /// Keeps the closing of `keys`, which were filed under `root`.
  func keep(ownDeviceId: String, root: String, _ keys: DeviceKeys) async throws
  /// The devices of the root `old` of ours moved with it to `new`.
  func follow(old: String, new: String) async throws
}

/// No closing is asked for and none is kept.
public struct NoKeyClosings: KeyClosings {
  public init() {}

  public func admits(ownDeviceId: String, _ keys: DeviceKeys) async throws -> Bool { true }

  public func keep(ownDeviceId: String, root: String, _ keys: DeviceKeys) async throws {}

  public func follow(old: String, new: String) async throws {}
}

/// The main device's store of the closings its linked devices signed (navia's `docs/protocol.md`,
/// 7.6, "Closings of a linked device"): nyx-android's `DeviceClosings`. Each is checked against the
/// DID it is given for before it is kept, and a DID this device cannot tell to be that device's is
/// passed over. The main device never signs one of its own.
public struct DeviceClosings: KeyClosings {
  static let askAgain: Int64 = 24 * 60 * 60 * 1000

  private let devices: DeviceStore
  private let closings: ClosingStore
  private let closer: any Closer
  private let accountDid: @Sendable () async throws -> String?
  private let outbox: @Sendable () -> SyncOutbox
  private let clock: any NyxClock

  public init(
    devices: DeviceStore, closings: ClosingStore, closer: any Closer,
    accountDid: @escaping @Sendable () async throws -> String?,
    outbox: @escaping @Sendable () -> SyncOutbox, clock: any NyxClock = SystemClock()
  ) {
    self.devices = devices
    self.closings = closings
    self.closer = closer
    self.accountDid = accountDid
    self.outbox = outbox
    self.clock = clock
  }

  public func admits(ownDeviceId: String, _ keys: DeviceKeys) async throws -> Bool {
    guard let closing = keys.close else {
      return try await closings.closings(ownDeviceId: ownDeviceId).isEmpty
    }
    return try await closer.owner(of: closing).map { same($0, keys.did) } ?? false
  }

  public func keep(ownDeviceId: String, root: String, _ keys: DeviceKeys) async throws {
    guard let closing = keys.close else { return }
    try await closings.putReported(
      DeviceClosingRecord(
        did: keys.did, ownDeviceId: ownDeviceId, via: root, sig: closing, account: false,
        link: false))
  }

  public func follow(old: String, new: String) async throws {
    try await closings.move(from: old, to: new)
  }

  /// The `closings` item of the linked device `device`: its account DID, the link DID of our pair
  /// and DIDs that are on our lists.
  public func take(from device: OwnDeviceRecord, _ given: DidClosings) async throws {
    if device.main { return }
    var held: [DeviceClosingRecord] = []
    for closing in given.rows {
      guard let did = try await closer.owner(of: closing), let row = try await devices.device(did),
        row.ownerDeviceId == device.id
      else { continue }
      held.append(
        DeviceClosingRecord(
          did: did, ownDeviceId: device.id, via: row.rootDid, sig: closing, account: false,
          link: false))
    }
    if let link = given.link, let did = try await closer.owner(of: link),
      same(did, device.linkPeerDid)
    {
      held.append(
        DeviceClosingRecord(
          did: did, ownDeviceId: device.id, via: device.linkOurDid, sig: link, account: false,
          link: true))
    }
    for row in held { try await closings.putReported(row) }
    // Only the holder of a DID's key can sign its closing, so this closes nothing that is not the
    // device's. One for a device, the first it gave, and never of a DID known as a device's or the
    // pair's: its row would keep the socket of that one from it
    guard let account = given.account,
      try await !closings.closings(ownDeviceId: device.id).contains(where: \.account),
      let did = try await closer.owner(of: account), !same(did, device.linkPeerDid),
      try await devices.device(did) == nil, let ours = try await accountDid()
    else { return }
    try await closings.put(
      DeviceClosingRecord(
        did: did, ownDeviceId: device.id, via: ours, sig: account, account: true, link: false))
  }

  /// Asks each linked device for the closings that are missing, at most once a day.
  public func ask() async throws {
    let now = clock.currentTimeMillis
    for device in try await devices.ownDevices() where !device.main {
      if device.name.allSatisfy(\.isWhitespace) { continue }
      if let asked = try await closings.askedAt(ownDeviceId: device.id),
        (0..<Self.askAgain).contains(now - asked)
      {
        continue
      }
      if try await isComplete(device) { continue }
      // Quiet: it waits for a frame to the device or for a connect, and the link pair wakes no
      // phone
      await outbox().queueFor(
        deviceId: device.id, items: [LinkItems.bare(.closingsWant)], send: .later)
      try await closings.noteAsked(ownDeviceId: device.id, at: now)
    }
  }

  /// Whether a closing is held for every DID the device is known by.
  private func isComplete(_ device: OwnDeviceRecord) async throws -> Bool {
    let held = try await closings.closings(ownDeviceId: device.id)
    let dids = Set(held.map { CodeUnitKey($0.did) })
    guard held.contains(where: \.account), dids.contains(CodeUnitKey(device.linkPeerDid)) else {
      return false
    }
    return try await devices.devices(ownedBy: device.id)
      .allSatisfy { dids.contains(CodeUnitKey($0.deviceDid)) }
  }

  private func same(_ one: String, _ other: String) -> Bool {
    one.utf8.elementsEqual(other.utf8)
  }
}
