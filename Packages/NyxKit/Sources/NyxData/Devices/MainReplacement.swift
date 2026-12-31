import Foundation
import NyxDomain
import NyxPersistence

/// What a linked device does about a main device whose ratchet identity key changed on the link
/// pair (navia's `docs/protocol.md`, 7.6): `SyncApplier` takes nothing from the pair, `unlink` and
/// `account-delete` included, until the person confirms on this device that they replaced it
/// themselves, or leaves the account.
public struct MainReplacement: Sendable {
  private let store: DeviceStore
  private let leaver: any DeviceLeaver

  public init(store: DeviceStore, leaver: any DeviceLeaver) {
    self.store = store
    self.leaver = leaver
  }

  /// Whether the main device was replaced and the person has not answered yet.
  public func isPending() async -> Bool {
    ((try? await store.replacedMain()) ?? nil) != nil
  }

  /// "It was me": the pair is read again.
  public func confirm() async {
    guard let main = (try? await store.replacedMain()) ?? nil else { return }
    try? await store.confirmMainReplaced(ownDeviceId: main.id)
  }

  /// "It was not me": this device closes its own accounts and wipes.
  public func unlink() async {
    await leaver.leave(notice: nil)
  }
}
