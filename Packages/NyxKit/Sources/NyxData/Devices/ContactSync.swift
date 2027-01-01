import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol

/// A chat made after linking, told to the account's linked devices (navia's `docs/protocol.md`,
/// 7.7, `contact`): the main device, which makes every chat, queues the rows of each new direct chat
/// and group as a `contact` item for each linked device. Below Maximum the item leaves in a moment;
/// at Maximum it waits for the link pair's own turn, since a frame there right after a new mailbox
/// would tie the two.
///
/// A chat that still waits for the other person goes to a computer alone, and again once it is
/// active: a phone of 1.0 leaves a chat it holds as it is, and would show it waiting for good. No
/// computer runs 1.0.
///
/// A chat on a mailbox is told only to a device whose pair is one too.
public struct ContactSync: NewContactRings {
  /// The platform a computer names itself by.
  static let computer = "desktop"

  private let store: DeviceStore
  private let directory: DeviceDirectory
  private let source: any ContactRowSource
  private let roots: OwnRoots
  private let outbox: SyncOutbox
  private let isMailbox: OwnDeviceLists.IsMailbox
  private let log = NyxLog(.chat)

  public init(
    store: DeviceStore, directory: DeviceDirectory, source: any ContactRowSource,
    roots: OwnRoots, outbox: SyncOutbox, isMailbox: @escaping OwnDeviceLists.IsMailbox
  ) {
    self.store = store
    self.directory = directory
    self.source = source
    self.roots = roots
    self.outbox = outbox
    self.isMailbox = isMailbox
  }

  public func contactActive(conversationId: String) async {
    await tell(conversationId, waiting: false) { _ in true }
  }

  public func contactWaiting(ownDid: String) async {
    do {
      let chats = try await roots.waiting()
      guard let chat = chats.first(where: { $0.root.utf8.elementsEqual(ownDid.utf8) }) else {
        return
      }
      await tell(chat.conversationId, waiting: true) { $0.platform == Self.computer }
    } catch {
      log.warning("A waiting chat was not told to the computers (\(errorTypeName(error)))")
    }
  }

  private func tell(
    _ conversationId: String, waiting: Bool, to takes: (OwnDeviceRecord) -> Bool
  ) async {
    do {
      guard try await directory.isMain() else { return }
      let root = try await roots.rootOfConversation(conversationId)
      var linked: [OwnDeviceRecord] = []
      for device in try await store.ownDevices() where takes(device) {
        if let root,
          try await !OwnDeviceLists.hears(device, of: root, isMailbox: isMailbox)
        {
          continue
        }
        linked.append(device)
      }
      if linked.isEmpty { return }
      guard let row = await source.contactRow(of: conversationId) else { return }
      // Marked ahead of the items: an end of the chat from here on takes them back
      await outbox.noteTold(conversationId, waiting: waiting)
      for device in linked
      where !outbox.comesWithSnapshot(device, conversationId: conversationId) {
        await outbox.queueFor(
          deviceId: device.id, items: [LinkItems.contact([row])], send: .later)
      }
      await outbox.sendSoon()
    } catch {
      log.warning("A new chat was not told to the linked devices (\(errorTypeName(error)))")
    }
  }
}

/// Every one of `hooks`, told of a chat that has just become active.
public struct NewContactHooks: NewContactRings {
  private let hooks: [any NewContactRings]

  public init(_ hooks: [any NewContactRings]) {
    self.hooks = hooks
  }

  public func contactActive(conversationId: String) async {
    for hook in hooks { await hook.contactActive(conversationId: conversationId) }
  }

  public func contactWaiting(ownDid: String) async {
    for hook in hooks { await hook.contactWaiting(ownDid: ownDid) }
  }
}
