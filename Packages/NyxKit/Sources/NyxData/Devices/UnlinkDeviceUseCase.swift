import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol

/// Removes a linked device from the account, from the main device (navia's `docs/protocol.md`,
/// 7.6, "Removing a device"): nyx-android's `UnlinkDeviceUseCase`.
///
/// The device is told to leave (`sync unlink`: it closes its own accounts and wipes through the
/// retire path) and the lists are signed anew without it. The peers get the new lists quietly,
/// behind the next frame to each of them, so a removal wakes no contact's phone; only for a device
/// the person says was lost or stolen are they all told at once.
/// Removal stops new messages to the device; it cannot erase what the device already holds. The
/// mediator is handed the closings the device signed, which end its DIDs there (`OwedCloses`). The
/// removal is stored whole, in one write, before anything is sent: the lock or the end of the
/// process on the way leaves nothing of it undone. The `unlink` is owed over the pair until the
/// mediator takes it (`OwedUnlinks`), so a device that cannot be reached still goes.
public final class UnlinkDeviceUseCase: Sendable {
  private let store: DeviceStore
  private let directory: DeviceDirectory
  private let lists: OwnDeviceLists
  private let outbox: SyncOutbox
  private let transport: any DeviceLinkTransport
  private let closes: OwedCloses
  private let unlinks: OwedUnlinks
  private let transaction: any DatabaseTransactionRunner
  private let flush: @Sendable () async -> Void
  private let log = NyxLog(.chat)

  public init(
    store: DeviceStore, directory: DeviceDirectory, lists: OwnDeviceLists, outbox: SyncOutbox,
    transport: any DeviceLinkTransport, closes: OwedCloses, unlinks: OwedUnlinks,
    transaction: any DatabaseTransactionRunner, flush: @escaping @Sendable () async -> Void
  ) {
    self.unlinks = unlinks
    self.transaction = transaction
    self.flush = flush
    self.closes = closes
    self.store = store
    self.directory = directory
    self.lists = lists
    self.outbox = outbox
    self.transport = transport
  }

  /// With `atOnce`, which only the person chooses, every contact is told now, and at Maximum the
  /// closings that go on a mailbox do not wait.
  ///
  /// The removal runs in a task of its own: what was confirmed is finished when the screen that
  /// asked is left.
  public func callAsFunction(_ ownDeviceId: String, atOnce: Bool = false) async -> UnlinkOutcome {
    await Task { await remove(ownDeviceId, atOnce: atOnce) }.value
  }

  private func remove(_ ownDeviceId: String, atOnce: Bool) async -> UnlinkOutcome {
    let found: OwnDeviceRecord?
    let isMain: Bool
    do {
      found = try await store.ownDevice(id: ownDeviceId)
      isMain = try await directory.isMain()
    } catch {
      log.warning("A device could not be read: \(errorTypeName(error))")
      return .failed
    }
    guard let device = found, !device.main, isMain else { return .refused }
    do {
      try await transaction {
        await outbox.forget(deviceId: device.id)
        // The lists first: they need the device's rows, which the removal retires
        try await lists.withdraw(ownDeviceId: device.id, atOnce: atOnce, held: true)
        try await closes.owe(ownDeviceId: device.id, atOnce: atOnce)
        try await store.oweUnlink(device)
        try await store.deleteOwnDevice(id: device.id)
      }
    } catch {
      log.warning("A device could not be removed: \(errorTypeName(error))")
      return .failed
    }
    let reached = await unlinks.tell(device)
    if !reached { log.debug("A removed device was not told") }
    await lists.sendWithdrawn()
    await closes.run()
    // The removal is whole by now; what does not get through stays owed, marked to go at once
    if atOnce { await flush() }
    return reached ? .removed : .removedUnreached
  }

  /// The linked device `ownDeviceId` left of its own choice and said so: it comes off the lists
  /// and the device list, and its pair is retired. Nothing is sent to it.
  public func left(ownDeviceId: String) async {
    guard let device = try? await store.ownDevice(id: ownDeviceId), !device.main,
      (try? await directory.isMain()) == true
    else { return }
    do {
      try await lists.withdraw(ownDeviceId: device.id)
      try await closes.owe(ownDeviceId: device.id)
      try await store.deleteOwnDevice(id: device.id)
    } catch {
      log.warning("A device that left could not be removed: \(errorTypeName(error))")
      return
    }
    await transport.retire(ourDid: device.linkOurDid, peerDid: device.linkPeerDid)
    await closes.run()
  }
}
