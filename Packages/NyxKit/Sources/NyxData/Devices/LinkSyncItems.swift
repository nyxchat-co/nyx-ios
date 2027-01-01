import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol

/// Where the `sync` items of linking, calls and payments land (navia's `docs/protocol.md`, 7.7),
/// once `SyncApplier` has checked that their sender may send them: nyx-android's `LinkSyncItems`.
/// Each goes to the code that owns it: the snapshot and the lists to the join, the device keys to
/// the main device's book of lists, `ask` and `answer` to the root requests, `tokens` and `ring` to
/// the hooks calls and payments fill, `closings-want` to a linked device's closings,
/// `closings` to the main device's store of them, and `unlink` and `account-delete` to the device leaving its account. An item that is not the shape of its
/// kind is dropped.
public struct LinkSyncItems: Sendable {
  private let join: @Sendable () -> JoinAccountUseCase
  private let lists: @Sendable () -> OwnDeviceLists
  private let requests: RootRequests
  private let tokens: any DeviceTokenHooks
  private let leaver: any DeviceLeaver
  private let closings: @Sendable () -> LinkedClosings
  private let held: @Sendable () -> DeviceClosings
  private let deviceListed: @Sendable () async -> Void
  private let deviceReady: @Sendable (String) async -> Void
  private let left: @Sendable (String) async -> Void
  private let contacts: (any ContactRowSource)?
  private let contactsFiled: @Sendable () async -> Void
  private let log = NyxLog(.chat)

  public init(
    join: @escaping @Sendable () -> JoinAccountUseCase,
    lists: @escaping @Sendable () -> OwnDeviceLists, requests: RootRequests,
    tokens: any DeviceTokenHooks = NoDeviceTokenHooks(), leaver: any DeviceLeaver,
    closings: @escaping @Sendable () -> LinkedClosings,
    held: @escaping @Sendable () -> DeviceClosings,
    deviceListed: @escaping @Sendable () async -> Void = {},
    deviceReady: @escaping @Sendable (String) async -> Void = { _ in },
    left: @escaping @Sendable (String) async -> Void = { _ in },
    contacts: (any ContactRowSource)? = nil,
    contactsFiled: @escaping @Sendable () async -> Void = {}
  ) {
    self.contacts = contacts
    self.contactsFiled = contactsFiled
    self.deviceListed = deviceListed
    self.deviceReady = deviceReady
    self.left = left
    self.join = join
    self.lists = lists
    self.requests = requests
    self.tokens = tokens
    self.leaver = leaver
    self.closings = closings
    self.held = held
  }

  public func take(_ item: SyncItem, from device: OwnDeviceRecord) async throws {
    guard case .linking(let kind, let body) = item else { return }
    switch kind {
    case .snapshot:
      if let chunk = LinkItems.snapshot(of: item) { await join().onSnapshot(chunk) }
    case .lists:
      if let value = LinkItems.lists(of: item) { await join().onLists(value) }
    case .deviceKeys:
      if let keys = LinkItems.deviceKeys(of: item) {
        try await lists().takeKeys(from: device, keys)
        await deviceReady(device.id)
        // The new device is given the tokens it needs to ring and to pay as soon as it is listed
        await deviceListed()
      }
    case .ask:
      if let ask = LinkItems.ask(of: item) { await requests.take(from: device, ask) }
    case .answer:
      if let answer = LinkItems.answer(of: item) { await requests.onAnswer(answer) }
    case .tokens:
      try await tokens.tokens(body)
    case .ring:
      try await tokens.ring(body)
    case .contact:
      // A chat the main device made after linking: filed, and a DID is minted for it
      // An app of 1.0 can send one ahead of the snapshot, which is filed only where there is no
      // chat and would then be refused
      if let rows = LinkItems.contact(of: item), let contacts,
        !(try await join().awaitsSnapshot()),
        !(await contacts.file(rows, fromMain: device.main)).isEmpty
      {
        await contactsFiled()
      }
    case .unlink:
      if try await join().resetBeforeDone() { return }
      await leaver.leave(notice: nil)
    case .accountDelete:
      await leaver.leave(notice: nil)
    case .left:
      await left(device.id)
    case .closingsWant:
      try await closings().answer(from: device)
    case .closings:
      if let given = LinkItems.closings(of: item) { try await held().take(from: device, given) }
    default:
      log.debug("A sync item with no owner dropped")
    }
  }
}

/// Hands the first frames of a link pair to the use case that owns each.
public struct LinkFrameTaker: LinkFrameHandler {
  private let join: @Sendable () -> JoinAccountUseCase
  private let link: @Sendable () -> LinkDeviceUseCase

  public init(
    join: @escaping @Sendable () -> JoinAccountUseCase,
    link: @escaping @Sendable () -> LinkDeviceUseCase
  ) {
    self.join = join
    self.link = link
  }

  public func take(type: String, from: String, to: String, body: JSONValue?) async throws {
    switch type {
    case DIDCommType.link.rawValue:
      if let linkBody = NyxProtocol.LinkBody.decode(body) {
        await join().onLink(ourDid: to, from: from, linkBody)
      }
    case DIDCommType.linkAccept.rawValue:
      if let accept = LinkAcceptBody.decode(body) { await link().accepted(peerDid: from, accept) }
    case DIDCommType.linkRefused.rawValue:
      if let refused = LinkRefusedBody.decode(body) { await join().onRefused(ourDid: to, refused) }
    default:
      break
    }
  }
}

/// What a linked device does when the main device removes it or deletes the account: it closes its
/// own accounts and wipes. A close that cannot reach the mediator does not keep the device: it is
/// erased anyway, since what it holds belongs to an account it has left.
public struct LeaveAccount: DeviceLeaver {
  private let delete: @Sendable () async -> DeleteAccountUseCase.Outcome
  private let eraseOnly: @Sendable () async throws -> Void
  private let note: @Sendable (ErasedNotice) -> Void
  private let log = NyxLog(.chat)

  public init(
    delete: @escaping @Sendable () async -> DeleteAccountUseCase.Outcome,
    eraseOnly: @escaping @Sendable () async throws -> Void,
    note: @escaping @Sendable (ErasedNotice) -> Void
  ) {
    self.delete = delete
    self.eraseOnly = eraseOnly
    self.note = note
  }

  public func leave(notice: ErasedNotice?) async {
    // Written first: it sits outside the wipe, which opens Welcome as soon as it is done
    if let notice { note(notice) }
    guard await delete() != .deleted else { return }
    log.warning("The account was not closed and erased on leaving; erasing only")
    try? await eraseOnly()
  }
}

/// What a device tells the account's other devices before its own account goes (navia's
/// `docs/protocol.md`, 7.7): from the main device `account-delete` to every linked device, from a
/// linked device `left` to the main device, which then takes it off its lists and its Linked
/// devices. A device that is offline runs it when it next connects, so the item is given a moment
/// to be taken; a device with no other device sends nothing.
public struct AccountDeleteSync: AccountDeleteNotice {
  private static let waitSteps = 10
  private static let waitStep: Duration = .milliseconds(500)

  private let store: DeviceStore
  private let directory: DeviceDirectory
  private let outbox: SyncOutbox
  private let sleeper: any Clock<Duration>

  public init(
    store: DeviceStore, directory: DeviceDirectory, outbox: SyncOutbox,
    sleeper: any Clock<Duration> = ContinuousClock()
  ) {
    self.store = store
    self.directory = directory
    self.outbox = outbox
    self.sleeper = sleeper
  }

  public func send() async {
    guard let devices = try? await store.ownDevices(), !devices.isEmpty else { return }
    let isMain = (try? await directory.isMain()) == true
    let owedTo: [OwnDeviceRecord]
    // Whether the item that tells of it is stored; for `left` the answer is in `owedTo`
    var queued = !isMain
    if isMain {
      owedTo = devices
    } else {
      guard let main = devices.first(where: \.main) else { return }
      let left = await outbox.queueFor(deviceId: main.id, items: [LinkItems.bare(.left)])
      // Nothing is waited for when the item was not stored: it does not go
      owedTo = left ? [main] : []
    }
    // Only an ACKed item leaves the queue; the wipe that follows takes the rest with it
    for _ in 0..<Self.waitSteps {
      // One that could not be queued leaves nothing owed and was never sent: it is queued again
      if !queued { queued = await outbox.queueLinking(LinkItems.bare(.accountDelete)) }
      var owed = !queued
      for device in owedTo where !(await outbox.nothingOwedTo(deviceId: device.id)) { owed = true }
      if !owed { return }
      try? await sleeper.sleep(for: Self.waitStep)
    }
  }
}
