import NyxDomain
import NyxPersistence
import NyxProtocol

/// Keeps telling a removed device to leave until the mediator takes the `unlink` (navia's
/// `docs/protocol.md`, 7.6, "Removing a device"). The device is gone from the account at once, but
/// one that was offline would keep the account's data if the item died with its row. In the same way
/// the main device is told `left` by a device whose join did not finish, which it would go on
/// listing. The pair stays open until the item is taken; then it is retired.
public actor OwedUnlinks: UnlinkRetry {
  private let store: DeviceStore
  private let transport: any DeviceLinkTransport
  private let isolated: any IsolatedMailboxes

  public init(
    store: DeviceStore, transport: any DeviceLinkTransport, isolated: any IsolatedMailboxes
  ) {
    self.store = store
    self.transport = transport
    self.isolated = isolated
  }

  /// A link mailbox authenticated: the `unlink` owed over it goes now, and no other pair's. At
  /// Maximum no main socket may come up to carry the retry of a connection, so the mailbox that
  /// holds the pair does.
  public func run(onLink did: String) async {
    for device in await owed() where device.linkOurDid.utf8.elementsEqual(did.utf8) {
      await NoMailboxDial.$active.withValue(true) { await tell(device) }
    }
  }

  /// The retry of a main connection. A pair on a mailbox of its own waits for its link.
  public func run() async {
    for device in await owed() where !(await isolated.isIsolated(device.linkOurDid)) {
      await tell(device)
    }
  }

  /// The main devices this one left, told now: the person is giving up a join, so a pair that is
  /// a mailbox is dialled.
  func tellMain() async {
    for device in await owed() where device.main { await tell(device) }
  }

  private func owed() async -> [OwnDeviceRecord] {
    (try? await store.owedUnlinks()) ?? []
  }

  /// Sends what is owed to `device`, dialling a pair that is a mailbox; true when the mediator
  /// took it.
  @discardableResult
  func tell(_ device: OwnDeviceRecord) async -> Bool {
    let frame = SyncBody.frameOf(
      [LinkItems.bare(device.main ? .left : .unlink)], from: device.linkOurDid,
      to: device.linkPeerDid)
    let result = await transport.send(
      envelope: frame, ourDid: device.linkOurDid, peerDid: device.linkPeerDid)
    switch result {
    case .acked, .refused:
      try? await store.settleUnlink(device)
      await transport.retire(ourDid: device.linkOurDid, peerDid: device.linkPeerDid)
    default:
      break
    }
    return result == .acked
  }
}
