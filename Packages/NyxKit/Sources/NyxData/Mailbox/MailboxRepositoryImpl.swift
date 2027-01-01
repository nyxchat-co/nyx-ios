import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence

/// The `mailboxes` table as the rest of the app reads it (`MailboxRegistry`). Nothing here logs a
/// DID or a conversation: which mailbox serves which chat is the linkage the mode exists to keep.
public final class MailboxRepositoryImpl: MailboxRegistry, MailboxDirectory {
  private let store: MailboxStore
  private let conversationStore: ConversationStore
  private let groupMemberStore: GroupMemberStore
  private let messages: @Sendable () -> any MessageRepository
  private let clock: any NyxClock
  private let devices: DeviceDirectory

  public convenience init(
    store: MailboxStore, conversationStore: ConversationStore, groupMemberStore: GroupMemberStore,
    devices: DeviceDirectory, messages: @escaping @Sendable () -> any MessageRepository
  ) {
    self.init(
      store: store, conversationStore: conversationStore, groupMemberStore: groupMemberStore,
      devices: devices, messages: messages, clock: SystemClock())
  }

  init(
    store: MailboxStore, conversationStore: ConversationStore, groupMemberStore: GroupMemberStore,
    devices: DeviceDirectory, messages: @escaping @Sendable () -> any MessageRepository,
    clock: any NyxClock
  ) {
    self.devices = devices
    self.store = store
    self.conversationStore = conversationStore
    self.groupMemberStore = groupMemberStore
    self.messages = messages
    self.clock = clock
  }

  public func mailboxDids() async throws -> [String] {
    try await store.dids()
  }

  /// The id of every direct chat, which a rotation's mailbox is bound to.
  public func directChatIds() async throws -> Set<String> {
    Set(
      try await conversationStore.getConversationsByType(ConversationType.direct.rawValue).map(\.id)
    )
  }

  /// Our DID on every direct chat, whatever its status, and our own DID in every group.
  public func ownDids() async throws -> Set<String> {
    let direct = try await conversationStore.getConversationsByType(
      ConversationType.direct.rawValue
    )
    .compactMap {
      ConversationMapper.toDomainModel($0).participants.first(where: \.isCurrentUser)?.userId
    }
    return Set(direct + (try await groupMemberStore.getAllOurGroupDids()))
  }

  public func dialableDids() async throws -> [String] {
    try await store.dialableDids()
  }

  public func rotatingOldDids() async throws -> [String] {
    try await store.rotatingOldDids()
  }

  public func movingBackDids() async throws -> [String] {
    try await store.movingBack()
  }

  public func restoreCount(of mailboxDid: String) async throws -> Int? {
    return try await store.get(did: mailboxDid)?.gen
  }

  /// The peer that may ring `mailboxDid`, as its chat changes. A linked device gives what stands
  /// now and no more: a block that came by sync, written at once, would time its mailboxes
  /// together. The mailbox's next link-up sends the chat as it stands then, and until then the
  /// device refuses the call itself.
  public func callPeers(mailboxDid: String) -> AsyncStream<String?> {
    let changes = Self.settled(store.observeCallPeer(did: mailboxDid))
    let (stream, continuation) = AsyncStream.makeStream(
      of: String?.self, bufferingPolicy: .bufferingNewest(1))
    let task = Task { [devices] in
      let main = (try? await devices.isMain()) == true
      for await peer in changes {
        continuation.yield(peer)
        if !main { break }
      }
      continuation.finish()
    }
    continuation.onTermination = { _ in task.cancel() }
    return stream
  }

  public func onLinkUp(mailboxDid: String) async throws {
    try await store.recordAuth(did: mailboxDid, at: clock.currentTimeMillis)
    guard let conversationId = try await store.get(did: mailboxDid)?.conversation,
      let entity = try await conversationStore.getConversationById(conversationId)
    else { return }
    let conversation = ConversationMapper.toDomainModel(entity)
    guard conversation.status == .active else { return }
    switch conversation.type {
    case .direct:
      guard let peer = conversation.participants.first(where: { !$0.isCurrentUser }) else { return }
      try await messages().flushAwaitingSession(ourDid: mailboxDid, peerDid: peer.userId)
    case .group:
      // What a group queued while the link was down is owed to each member, one by one
      for member in try await groupMemberStore.getOtherMemberDids(groupId: conversationId) {
        try await messages().flushAwaitingSession(ourDid: mailboxDid, peerDid: member)
      }
    default:
      return
    }
  }

  // MARK: MailboxDirectory

  public func mailboxConversationIds() -> AsyncStream<Set<String>> {
    Self.settled(store.observeConversationIds())
  }

  public func progress() -> AsyncStream<MailboxMigrationProgress> {
    let (stream, continuation) = AsyncStream.makeStream(
      of: MailboxMigrationProgress.self, bufferingPolicy: .bufferingNewest(1))
    let source = store.observeProgress()
    let task = Task {
      do {
        for try await value in source {
          continuation.yield(
            MailboxMigrationProgress(
              moved: value.moved, total: value.total, waiting: value.waiting,
              waitingBack: value.waitingBack, quiet: value.quiet, quietBack: value.quietBack))
        }
      } catch {}
      continuation.finish()
    }
    continuation.onTermination = { _ in task.cancel() }
    return stream
  }

  public func activities() async throws -> [MailboxActivityRow] {
    let owing = Set(try await store.owing(now: clock.currentTimeMillis).map(CodeUnitKey.init))
    return try await store.sweepable().map {
      MailboxActivityRow(
        did: $0.did, lastAuthAtMs: $0.lastAuthAt, owes: owing.contains(CodeUnitKey($0.did)))
    }
  }

  public func wakeKeyOwners() async throws -> [(wakeKey: Data, did: String)] {
    try await store.all().filter { $0.state != .closed }.map { (wakeKey: $0.wakeKey, did: $0.did) }
  }

  public func mailboxDid(conversationId: String) async throws -> String? {
    try await store.get(conversation: conversationId)?.did
  }

  public func socket(ofMarkOn did: String) async throws -> MarkSocket {
    if let own = try await store.get(did: did) { return Self.socket(of: own) }
    if let chat = try await conversation(withParticipant: did) {
      guard let ours = chat.participants.first(where: \.isCurrentUser)?.userId else {
        return .unknown
      }
      return try await socket(ofOwn: ours)
    }
    if let member = try await groupMemberStore.findMemberByGroupDid(did) {
      guard let ours = try await groupMemberStore.getOurGroupDid(groupId: member.groupId) else {
        return .unknown
      }
      return try await socket(ofOwn: ours)
    }
    // Our own DID in a group, which no mailbox holds
    if try await groupMemberStore.findGroupIdByOurDid(did) != nil { return .main }
    return .unknown
  }

  /// The socket of a chat or group whose own DID is `ours`: its mailbox, or the main socket when
  /// no mailbox row names the DID.
  private func socket(ofOwn ours: String) async throws -> MarkSocket {
    guard let row = try await store.get(did: ours) else { return .main }
    return Self.socket(of: row)
  }

  private static func socket(of row: MailboxRecord) -> MarkSocket {
    row.state == .closed ? .unknown : .mailbox(row.did)
  }

  private func conversation(withParticipant did: String) async throws -> Conversation? {
    let candidates = try await conversationStore.findPeerConversationCandidates(did)
    return ConversationMapper.firstWithParticipant(candidates, did).map {
      ConversationMapper.toDomainModel($0)
    }
  }

  private static func settled<Value: Sendable>(_ source: AsyncThrowingStream<Value, any Error>)
    -> AsyncStream<Value>
  {
    let (stream, continuation) = AsyncStream.makeStream(
      of: Value.self, bufferingPolicy: .bufferingNewest(1))
    let task = Task {
      do {
        for try await value in source { continuation.yield(value) }
      } catch {}
      continuation.finish()
    }
    continuation.onTermination = { _ in task.cancel() }
    return stream
  }
}
