import NyxDomain
import NyxPersistence
import NyxProtocol

/// Keeps telling a removed device to leave until the mediator takes the `unlink` (navia's
/// `docs/protocol.md`, 7.6, "Removing a device"). The device is gone from the account at once, but
/// one that was offline would keep the account's data if the item died with its row. The pair stays
/// open until the item is taken; then it is retired.
public actor OwedUnlinks: UnlinkRetry {
  private let store: DeviceStore
  private let transport: any DeviceLinkTransport

  public init(store: DeviceStore, transport: any DeviceLinkTransport) {
    self.store = store
    self.transport = transport
  }

  /// A link mailbox authenticated: the `unlink` owed over it goes now. At Maximum no main socket may
  /// come up to carry the retry of a connection, so the mailbox that holds the pair does.
  public func run(onLink did: String) async {
    guard ((try? await store.owedUnlinks()) ?? []).contains(where: { $0.linkOurDid == did }) else {
      return
    }
    await run()
  }

  public func run() async {
    for device in (try? await store.owedUnlinks()) ?? [] {
      let frame = SyncBody.frameOf(
        [LinkItems.bare(.unlink)], from: device.linkOurDid, to: device.linkPeerDid)
      switch await transport.send(
        envelope: frame, ourDid: device.linkOurDid, peerDid: device.linkPeerDid)
      {
      case .acked, .refused:
        try? await store.settleUnlink(id: device.id)
        await transport.retire(ourDid: device.linkOurDid, peerDid: device.linkPeerDid)
      default:
        break
      }
    }
  }
}
