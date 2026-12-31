import NyxData
import NyxPay
import NyxPersistence
import NyxProtocol

/// `PayDevices` over the own-device table and the sync outbox: the tokens go to a linked device
/// over its link pair.
struct OwnPayDevices: PayDevices {
  let directory: DeviceDirectory
  let store: DeviceStore
  let outbox: @Sendable () -> SyncOutbox

  func isMain() async -> Bool { (try? await directory.isMain()) ?? true }

  func linked() async -> [String] {
    ((try? await store.ownDevices()) ?? []).filter { !$0.main }.map(\.id)
  }

  func send(to deviceId: String, _ items: [SyncItem]) async {
    await outbox().queueFor(deviceId: deviceId, items: items, send: .unasked)
  }
}
