import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol

/// A chat made after linking, told to the account's linked devices (navia's `docs/protocol.md`,
/// 7.7, `contact`): the main device, which makes every chat, queues the rows of each new direct chat
/// and group as a `contact` item for each linked device. The item leaves behind the next frame of
/// the person or at connect, never at once.
public struct ContactSync: NewContactRings {
  private let store: DeviceStore
  private let directory: DeviceDirectory
  private let source: any ContactRowSource
  private let outbox: SyncOutbox
  private let log = NyxLog(.chat)

  public init(
    store: DeviceStore, directory: DeviceDirectory, source: any ContactRowSource,
    outbox: SyncOutbox
  ) {
    self.store = store
    self.directory = directory
    self.source = source
    self.outbox = outbox
  }

  public func contactActive(conversationId: String) async {
    do {
      guard try await directory.isMain() else { return }
      let linked = try await store.ownDevices()
      if linked.isEmpty { return }
      guard let row = await source.contactRow(of: conversationId) else { return }
      for device in linked {
        await outbox.queueFor(
          deviceId: device.id, items: [LinkItems.contact([row])], flushNow: false)
      }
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
}
