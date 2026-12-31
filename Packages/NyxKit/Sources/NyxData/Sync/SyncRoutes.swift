import NyxDomain
import NyxPersistence

/// Which DIDs a `sync` item of one chat travels between. At Maximum a chat's items go between that
/// chat's own mailboxes of the two devices, so no frame ties two chats together and the link pair
/// carries nothing of any chat: nyx-android's `SyncRoutes`.
public protocol SyncRoutes: IsolatedMailboxes {
  /// Whether the items of a chat travel on the chat's own mailboxes instead of the link pair.
  func perConversation() async -> Bool

  /// (our DID, the other device's DID) for `conversationId` between this device and `device`, or
  /// nil while one of the two mailboxes does not exist yet.
  func pair(of device: OwnDeviceRecord, conversationId: String) async throws
    -> (our: String, peer: String)?

  /// The chat a frame from `from` to `to` belongs to when it is one of our devices talking in it,
  /// or nil. Both name our own root there. A store that cannot be read throws, so the frame is not
  /// taken for one of no chat.
  func conversation(from: String, to: String) async throws -> String?

  /// The chat a frame of the person to `peerDid`, a root of a peer or one of its devices, belongs
  /// to, or nil when no chat of ours has it.
  func conversation(ofPeer peerDid: String) async -> String?

  /// Whether `ourDid` is a mailbox, whatever the level is now.
  func isMailbox(_ ourDid: String) async -> Bool
}

/// Everything on the link pair, as at the other levels.
public struct LinkPairSyncRoutes: SyncRoutes {
  public init() {}

  public func perConversation() async -> Bool { false }

  public func pair(of device: OwnDeviceRecord, conversationId: String) async throws -> (
    our: String, peer: String
  )? { nil }

  public func conversation(from: String, to: String) async throws -> String? { nil }

  public func conversation(ofPeer peerDid: String) async -> String? { nil }

  public func isIsolated(_ ourDid: String) async -> Bool { false }

  public func isMailbox(_ ourDid: String) async -> Bool { false }

  public func isolatedDid(ofConversation conversationId: String) async throws -> String? { nil }
}

/// The routes of the maximum anonymity mode: one mailbox pair for each chat.
public struct MailboxSyncRoutes: SyncRoutes {
  private let anonymity: any MaximumAnonymityRepository
  private let store: DeviceStore
  private let roots: OwnRoots
  private let wire: any WhistleWire
  private let whistles: any WhistleWire

  /// `wire` carries every account with a link of its own, `whistles` the whistle accounts alone.
  public init(
    anonymity: any MaximumAnonymityRepository, store: DeviceStore, roots: OwnRoots,
    wire: any WhistleWire, whistles: any WhistleWire
  ) {
    self.anonymity = anonymity
    self.store = store
    self.roots = roots
    self.wire = wire
    self.whistles = whistles
  }

  /// At Maximum every account with a link of its own is isolated, and a whistle account is at every
  /// level: nothing that covers several chats writes on it or dials it. A closed Navia cannot tell:
  /// at Maximum nothing is then sent on a guess, and below it the DID counts as any chat's.
  public func isIsolated(_ ourDid: String) async -> Bool {
    if anonymity.isOn { return (try? await wire.carries(ourDid)) ?? true }
    return (try? await whistles.carries(ourDid)) ?? false
  }

  /// A closed Navia cannot tell: the DID then counts as one.
  public func isMailbox(_ ourDid: String) async -> Bool {
    (try? await wire.carries(ourDid)) ?? true
  }

  public func isolatedDid(ofConversation conversationId: String) async throws -> String? {
    guard anonymity.isOn, let did = try await roots.rootOfConversation(conversationId),
      await isIsolated(did)
    else { return nil }
    return did
  }

  public func perConversation() async -> Bool { anonymity.isOn }

  public func pair(of device: OwnDeviceRecord, conversationId: String) async throws -> (
    our: String, peer: String
  )? {
    guard let root = try await roots.rootOfConversation(conversationId) else { return nil }
    if try await DeviceDirectory(store: store).isMain() {
      guard
        let theirs = try await store.devices(ownedBy: device.id)
          .first(where: { $0.rootDid == root })?.deviceDid
      else { return nil }
      return (root, theirs)
    }
    // The main device speaks as the root itself
    guard let ours = try await store.thisDevice(root: root) else { return nil }
    return (ours, root)
  }

  public func conversation(from: String, to: String) async throws -> String? {
    guard await perConversation(), from == to else { return nil }
    return try await roots.of(from)?.conversationId
  }

  public func conversation(ofPeer peerDid: String) async -> String? {
    guard let root = try? await DeviceDirectory(store: store).rootOf(peerDid) else { return nil }
    return try? await roots.all().first { $0.peers.contains(root) }?.conversationId
  }
}
