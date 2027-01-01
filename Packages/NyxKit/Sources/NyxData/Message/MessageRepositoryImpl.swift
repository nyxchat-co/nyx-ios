import Foundation
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxNetwork
import NyxPersistence
import NyxProtocol
import os

/// `MessageRepository` over the encrypted database and Navia.
///
/// Every message is stored in the database, which the chat reads; Navia packs what goes on the
/// wire, unpacks what comes off it, and keeps a packed copy of each text sent.
///
/// A mute or unmute, a status change (a conversation turning `active`), a delete and a `pending`
/// row's removal each ask the advertise writer to advertise our DID in that conversation again
/// (`MediatorAdvertising.advertiseLater(_:)`).
///
/// An attachment message (`docs/protocols/attachments.md`, "On the device") goes through the same
/// path once its items are uploaded (`dispatchUploaded(_:)`): the send queue, the wait for the
/// socket and the group fan-out, with the descriptor in place of the text, built from the
/// uploaded items (`OutgoingAttachments`), and in a group the protocol fallback for each member
/// that cannot take it. Its packed copies stay out of the Navia store. Until its items are
/// uploaded, the transfer layer owns the row: the stale sweep leaves it to it, a resend resumes it
/// there, or, past its replay window, sends it as a new message, and a message or conversation
/// delete takes its files with it.
///
/// A peer message is `sent` only when the mediator ACKs the id of its forward
/// (`WebSocketRepository.sendRouted(_:)`): a NACK is a refusal, never `sent`. A NACK of
/// `update_required` holds the send, which stays `sending` for the update (`heldForUpdate(_:)`);
/// one of `rate_limited` holds it outside the shared queues for the `retry_after_s` it names, or
/// ends it `failed` for the outbox when that is longer
/// (`sendConfirmed(copies:failureLog:repack:onAcked:)`).
///
/// Ids, DIDs and statuses read from the database compare by their code units, as Kotlin's
/// `String.equals` compares them. Logs carry counts and fixed text only, never an id, a DID or a
/// body.
public final class MessageRepositoryImpl: MessageRepository, AttachmentDispatch,
  ScheduledMessageRepository
{
  /// The one status a send attempt settles from: every attempt starts by writing `sending`.
  static let settleFrom = [MessageStatus.sending.rawValue]

  /// The one status a resend claims a row from. The outbox exists for `failed` rows; a row in any
  /// other status is either on the wire already or confirmed by its recipient.
  static let resendFrom = [MessageStatus.failed.rawValue]

  /// The statuses a whistle's queue is claimed from: the first message is stored `sending` when
  /// the whistle opens, and the stale sweep may have moved it, or a later one, to `failed`.
  static let flushFrom = [MessageStatus.sending.rawValue, MessageStatus.failed.rawValue]

  /// The statuses of an attachment message of ours whose descriptor has not left: a delete cancels
  /// it, blobs included (`docs/protocols/attachments.md`, "On the device").
  static let cancellableFrom = [MessageStatus.sending.rawValue, MessageStatus.failed.rawValue]

  /// A receipt may land before the send path settles, so `sending` is as deliverable as `sent`.
  /// This is the whole set in a group: one member's receipt says nothing about the others, so a
  /// `failed` group row stays for the outbox to replay to the members whose copy failed.
  static let deliverableFrom = [MessageStatus.sending.rawValue, MessageStatus.sent.rawValue]

  /// Direct and whistle conversations have one recipient, so their receipt also settles `failed`:
  /// an attempt can be marked failed after its frame left (a send cancelled between the socket
  /// write and the settle, or a row recovered after a process death), and the receipt proves the
  /// only recipient stored it.
  static let deliverableFromSingleRecipient = deliverableFrom + [MessageStatus.failed.rawValue]

  /// The statuses of a group message that reached somebody: a replay goes to its `failed`
  /// recipients only, and the message keeps its status (`docs/protocols/groups.md`, "Reliability").
  static let replayToFailedRecipientsOf = [
    MessageStatus.sent.rawValue, MessageStatus.delivered.rawValue,
  ]

  /// The one status a recipient row's send result moves it from: the attempt wrote `sending`.
  static let recipientSettleFrom = [MessageRecipientStatus.sending.rawValue]

  /// The one status a replay claims a recipient row from.
  static let recipientResendFrom = [MessageRecipientStatus.failed.rawValue]

  /// The one status a session's arrival moves a recipient row from.
  static let recipientAwaitingFrom = [MessageRecipientStatus.awaitingSession.rawValue]

  /// A receipt from a recipient proves their copy arrived, so it moves the row from any status
  /// short of `delivered`, `failed` included.
  static let recipientDeliverableFrom = [
    MessageRecipientStatus.sending.rawValue, MessageRecipientStatus.sent.rawValue,
    MessageRecipientStatus.failed.rawValue,
  ]

  /// The category of the packed copies kept in the Navia store.
  static let backupCategory = "messages"

  static let fieldID = "id"
  static let fieldType = "type"
  private static let fieldFrom = "from"
  private static let fieldTo = "to"
  static let fieldBody = "body"
  private static let fieldIDs = "ids"
  /// The most wire ids one `resolveQuoted` query names, under SQLite's limit on variables.
  static let existingIdsChunk = 500

  let messageStore: MessageStore
  let conversationStore: ConversationStore
  let groupMemberStore: GroupMemberStore
  let groupInviteStore: GroupInviteStore
  let groupRosterOutboxStore: GroupRosterOutboxStore
  let chatDeleteOutboxStore: ChatDeleteOutboxStore
  let contactStore: ContactStore
  let callStore: GRDBCallStore
  let navia: any MessageNavia
  let webSocketRepository: any WebSocketRepository
  let groupRepository: any GroupRepository
  let transaction: any DatabaseTransactionRunner
  let mediatorAuthAdvertiser: any MediatorAdvertising
  /// What follows each frame the user writes to a peer (`PeerFrameFollower`), read when one goes
  /// out: the follower's own dependencies include this repository.
  let followers: @Sendable () -> (any PeerFrameFollower)?
  /// The linked devices of each peer root: what a copy of a message goes to besides the root. Nil
  /// where no peer has any.
  let devices: DeviceDirectory?
  let whistleWire: any WhistleWire
  let outgoingAttachments: any OutgoingAttachments
  /// Pays for the marks a `payment_required` NACK asks for; nil where nothing is paid.
  let payFunding: (any PayFunding)?
  /// Closes the mailbox of a chat that is deleted; nil where there are no mailboxes.
  let mailboxCloser: (any MailboxClosing)?
  /// Told which chats cannot send until somebody has paid.
  let paymentNotices: (any PaymentNotices)?
  let clock: any NyxClock
  let sleeper: any Clock<Duration>
  let log: NyxLog

  /// Marks a send that must not sleep on a `rate_limited` NACK (`sendConfirmed`): the outbox
  /// replays, which run one message at a time under the sweep's lock, and the whistle flush, which
  /// runs in the inbound dispatch stage.
  @TaskLocal static var noRateLimitHold = false

  /// Marks the sends of a message written before them: a resend of history (`resendUndelivered`)
  /// and every replay of the outbox (`resend`, `resendToFailedRecipients`). The envelopes they
  /// build carry the message's own time (`putSentAt`).
  @TaskLocal static var writtenEarlier = false

  /// Collects how each send of a resend of history ended: the row stays `sent` either way, so
  /// `settle` and the places that leave a row owed are the only ones that see it.
  @TaskLocal static var resendOutcomes: OSAllocatedUnfairLock<[CodeUnitKey: ResendOutcome]>?

  /// The ids the mediator took in a resend of history that is still owed, by pair: the next pass
  /// of the same debt leaves them alone. In memory only; after a process death the peer drops the
  /// duplicates.
  let resentRows = OSAllocatedUnfairLock(initialState: [RatchetPair: Set<CodeUnitKey>]())

  /// Messages this process is actively sending right now, with the number of attempts holding
  /// each one.
  ///
  /// `failStaleSendingMessages(olderThan:)` uses it to tell a row we are working on from one
  /// abandoned by a process death. It matters because a resend keeps the message's original
  /// timestamp, so an in-flight replay of yesterday's message looks stale the instant it starts,
  /// and settling it would hand the outbox a message that is still on the wire. Every attempt
  /// registers here before its row enters `sending` (see `tracked(_:_:)`), so the sweep sees each
  /// `sending` row this process wrote as in flight from its very first moment.
  ///
  /// A count rather than a set: an attempt that registers and then finds the row already claimed
  /// backs out, and its exit leaves the registration of the attempt that is still sending intact.
  let inFlight: SendsInFlight

  /// The messages whose first send is running now (`sendToConversation`). Only these are held
  /// `sending` when the socket is down (`holdOrFail`); a replay of a `failed` row that finds the
  /// socket down goes back to `failed`, as it always did.
  let firstSends = OSAllocatedUnfairLock(initialState: Set<CodeUnitKey>())

  /// The messages a first send left `sending` because the socket stayed down, by id: a dimmed
  /// bubble the person wrote offline. `heldOfflineMessages()` hands them to the outbox, which
  /// replays them from `sending` (`resendHeld(messageId:)`) when a connection authenticates. Held
  /// in memory only: after a process death the first sweep of the process settles the same rows
  /// whatever their age.
  let heldOffline = OSAllocatedUnfairLock(initialState: [CodeUnitKey: HeldSend]())

  /// How the send of one row of a resend of history ended.
  enum ResendOutcome {
    /// The mediator took the copy.
    case acked
    /// The mediator refused it for good, or the conversation cannot take it: the row stays as it is.
    case refused
    /// The connection, the clock or the mediator's limits stopped it: still owed.
    case owed
  }

  struct HeldSend {
    let conversationId: String
    let timestamp: Int64
  }

  /// Serialises `getOrCreateNoteToSelf()`, whose lookup and insert are one step.
  let noteToSelfLock = AsyncLock()

  /// What tells the other devices of the account what the person did here, set once the session
  /// is built (`setSyncRecorder(_:)`).
  let syncRecorder = OSAllocatedUnfairLock<(any SyncRecording)?>(initialState: nil)

  /// Says whether a contact can know this linked device yet, set with `syncRecorder`
  /// (`setIntroductions(_:)`); nil is a device that is never a linked one.
  let introductions = OSAllocatedUnfairLock<(@Sendable () -> Introductions)?>(initialState: nil)

  /// Whether the history of a linked device is still to come, set with `syncRecorder`
  /// (`setHistoryOwed(_:)`); nil is never.
  let historyOwed = OSAllocatedUnfairLock<(@Sendable () async throws -> Bool)?>(initialState: nil)

  /// One send queue per conversation, so a conversation's messages leave in the order they were
  /// sent.
  ///
  /// A recipient orders messages by arrival (the envelope carries no send time), so the order
  /// frames leave in is the order the conversation reads in. Sends that wait out a reconnect all
  /// wake on the same connection change, and the pack and backup after that are Navia calls that
  /// finish in any order, so without a queue the socket writes land in whatever order those calls
  /// complete. The queue is first come, first served, so it keeps call order. Keyed by
  /// conversation so a group fan-out never holds up another chat. Internal so a test can wait until
  /// a send is queued behind another (`KeyedSerialExecutor.waiterCount(for:)`).
  let sendQueues = KeyedSerialExecutor<CodeUnitKey>()

  /// The repository of the app's stores, packing with `naviaManager`, sending on
  /// `webSocketRepository`, and handing attachment messages' items to `outgoingAttachments`.
  /// `clock` gives the times recipient rows are stamped with and the edit window is measured on.
  public convenience init(
    messageStore: MessageStore,
    conversationStore: ConversationStore,
    groupMemberStore: GroupMemberStore,
    groupInviteStore: GroupInviteStore,
    groupRosterOutboxStore: GroupRosterOutboxStore,
    chatDeleteOutboxStore: ChatDeleteOutboxStore,
    contactStore: ContactStore,
    callStore: GRDBCallStore,
    naviaManager: NaviaManager,
    webSocketRepository: any WebSocketRepository,
    groupRepository: any GroupRepository,
    transaction: any DatabaseTransactionRunner,
    mediatorAuthAdvertiser: any MediatorAdvertising,
    whistleWire: any WhistleWire,
    outgoingAttachments: any OutgoingAttachments,
    payFunding: (any PayFunding)? = nil,
    mailboxCloser: (any MailboxClosing)? = nil,
    paymentNotices: (any PaymentNotices)? = nil,
    followers: @escaping @Sendable () -> (any PeerFrameFollower)? = { nil },
    devices: DeviceDirectory? = nil,
    clock: any NyxClock = SystemClock(),
    sleeper: any Clock<Duration> = ContinuousClock(),
    inFlight: SendsInFlight = SendsInFlight()
  ) {
    self.init(
      messageStore: messageStore, conversationStore: conversationStore,
      groupMemberStore: groupMemberStore, groupInviteStore: groupInviteStore,
      groupRosterOutboxStore: groupRosterOutboxStore, chatDeleteOutboxStore: chatDeleteOutboxStore,
      contactStore: contactStore, callStore: callStore,
      navia: naviaManager,
      webSocketRepository: webSocketRepository, groupRepository: groupRepository,
      transaction: transaction,
      mediatorAuthAdvertiser: mediatorAuthAdvertiser, whistleWire: whistleWire,
      outgoingAttachments: outgoingAttachments, payFunding: payFunding,
      mailboxCloser: mailboxCloser, paymentNotices: paymentNotices, followers: followers,
      devices: devices, clock: clock, sleeper: sleeper, inFlight: inFlight, log: NyxLog(.chat))
  }

  init(
    messageStore: MessageStore,
    conversationStore: ConversationStore,
    groupMemberStore: GroupMemberStore,
    groupInviteStore: GroupInviteStore,
    groupRosterOutboxStore: GroupRosterOutboxStore,
    chatDeleteOutboxStore: ChatDeleteOutboxStore,
    contactStore: ContactStore,
    callStore: GRDBCallStore,
    navia: any MessageNavia,
    webSocketRepository: any WebSocketRepository,
    groupRepository: any GroupRepository,
    transaction: any DatabaseTransactionRunner,
    mediatorAuthAdvertiser: any MediatorAdvertising,
    whistleWire: any WhistleWire,
    outgoingAttachments: any OutgoingAttachments,
    payFunding: (any PayFunding)? = nil,
    mailboxCloser: (any MailboxClosing)? = nil,
    paymentNotices: (any PaymentNotices)? = nil,
    followers: @escaping @Sendable () -> (any PeerFrameFollower)? = { nil },
    devices: DeviceDirectory? = nil,
    clock: any NyxClock,
    sleeper: any Clock<Duration> = ContinuousClock(),
    inFlight: SendsInFlight = SendsInFlight(),
    log: NyxLog
  ) {
    self.messageStore = messageStore
    self.conversationStore = conversationStore
    self.groupMemberStore = groupMemberStore
    self.groupInviteStore = groupInviteStore
    self.groupRosterOutboxStore = groupRosterOutboxStore
    self.chatDeleteOutboxStore = chatDeleteOutboxStore
    self.contactStore = contactStore
    self.callStore = callStore
    self.navia = navia
    self.webSocketRepository = webSocketRepository
    self.groupRepository = groupRepository
    self.transaction = transaction
    self.mediatorAuthAdvertiser = mediatorAuthAdvertiser
    self.whistleWire = whistleWire
    self.outgoingAttachments = outgoingAttachments
    self.payFunding = payFunding
    self.mailboxCloser = mailboxCloser
    self.paymentNotices = paymentNotices
    self.followers = followers
    self.devices = devices
    self.clock = clock
    self.sleeper = sleeper
    self.inFlight = inFlight
    self.log = log
  }

  // MARK: - Reads

  /// The conversations the user can open that are not hidden
  /// (`ConversationStore.getActiveConversations()`), each with its latest message.
  public func getConversations() -> AsyncThrowingStream<[Conversation], any Error> {
    withLastCalls(withLastMessages(conversationStore.getActiveConversationsWithNicknames()))
  }

  public func getConversationsIncludingHidden() -> AsyncThrowingStream<[Conversation], any Error> {
    withLastMessages(conversationStore.getActiveConversationsIncludingHiddenWithNicknames())
  }

  public func getHiddenConversations() -> AsyncThrowingStream<[Conversation], any Error> {
    withLastMessages(conversationStore.observeHiddenConversationsWithNicknames())
  }

  /// Each row of `rows` as a domain model with its latest message, and its newest reaction when
  /// that is newer.
  private func withLastMessages(
    _ rows: AsyncThrowingStream<[ConversationStore.Nicknamed], any Error>
  ) -> AsyncThrowingStream<[Conversation], any Error> {
    let members = distinctUntilChanged(
      mapStream(conversationStore.observeMemberContacts()) { $0.compactMapValues(\.nickname) })
    let ticked = combineLatest([
      mapStream(rows) { Tick.rows($0) },
      mapStream(members) { Tick.memberNicknames($0) },
      mapStream(expiryTicks()) { _ in Tick.time },
    ])
    return mapStreamAsync(ticked) { [self] sources in
      var entities: [ConversationStore.Nicknamed] = []
      var memberNicknames: [String: String] = [:]
      for source in sources {
        switch source {
        case .rows(let value): entities = value
        case .memberNicknames(let value): memberNicknames = value
        case .time: break
        }
      }
      var conversations: [Conversation] = []
      for row in entities {
        var conversation = try await withLastMessage(row.record, local: row.local)
        if conversation.type == .group { conversation.memberNicknames = memberNicknames }
        conversations.append(conversation)
      }
      return conversations
    }
  }

  private enum Tick: Sendable {
    case rows([ConversationStore.Nicknamed])
    case memberNicknames([String: String])
    case time
  }

  /// Yields at once, and again each time a message runs out of time, so that a preview of a
  /// message that the chat hides (its row stays until the sweep takes it) is read anew when its
  /// time comes.
  private func expiryTicks() -> AsyncThrowingStream<Int, any Error> {
    let (stream, continuation) = AsyncThrowingStream.makeStream(
      of: Int.self, throwing: (any Error).self, bufferingPolicy: .bufferingNewest(1))
    let count = OSAllocatedUnfairLock(initialState: 0)
    let tick: @Sendable () -> Void = {
      continuation.yield(
        count.withLock { value in
          value += 1
          return value
        })
    }
    let watching = Task { [messageStore, clock] in
      var wake: Task<Void, Never>?
      defer { wake?.cancel() }
      do {
        for try await _ in distinctUntilChanged(messageStore.observeNextClock()) {
          wake?.cancel()
          tick()
          wake = Task {
            while let next = try? await messageStore.nextClock(after: clock.currentTimeMillis) {
              while clock.currentTimeMillis < next {
                let remaining = next - clock.currentTimeMillis
                try? await Task.sleep(for: .milliseconds(min(remaining, 30_000)))
                if Task.isCancelled { return }
              }
              tick()
            }
          }
        }
        continuation.finish()
      } catch {
        continuation.finish(throwing: error)
      }
    }
    continuation.onTermination = { _ in watching.cancel() }
    return stream
  }

  /// `conversations` with the newest call of each direct chat laid over where it is newer than the
  /// chat's last message (`Conversation.listing(lastCall:)`), so the list, the archive and the
  /// share targets all preview it. The call log is read as one row per chat and only a change of
  /// those rows re-emits.
  private func withLastCalls(
    _ conversations: AsyncThrowingStream<[Conversation], any Error>
  ) -> AsyncThrowingStream<[Conversation], any Error> {
    let calls = distinctUntilChanged(callStore.observeNewestCalls())
    let combined = combineLatest([
      mapStream(conversations) { Source.conversations($0) },
      mapStream(calls) { Source.calls($0) },
    ])
    return mapStream(combined) { sources in
      var chats: [Conversation] = []
      var newest: [String: CallLogEntry] = [:]
      for source in sources {
        switch source {
        case .conversations(let value): chats = value
        case .calls(let value): newest = value
        }
      }
      return chats.map { $0.listing(lastCall: newest[$0.id]) }
    }
  }

  private enum Source: Sendable {
    case conversations([Conversation])
    case calls([String: CallLogEntry])
  }

  public func getMessageWindow(conversationId: String, limit: Int) -> AsyncThrowingStream<
    MessageWindow, any Error
  > {
    // One row more than asked for tells whether older messages exist, without a count query
    let size = max(limit, 0)
    let window = mapStreamAsync(
      messageStore.getMessagesWithAttachmentsForConversationWindow(conversationId, limit: size + 1)
    ) { rows in
      // The rows are newest first, so the extra one is the last; the screen wants oldest first
      var messages = try MessageMapper.toDomainModelsWithAttachments(
        Array(rows.prefix(size).reversed()))
      for index in messages.indices where messages[index].status == .sending {
        messages[index] = try await self.asShown(messages[index])
      }
      return MessageWindow(messages: messages, hasOlder: rows.count > size)
    }
    return distinctUntilChanged(window)
  }

  public func getMessageHoldingAttachment(conversationId: String, attachmentId: String)
    -> AsyncThrowingStream<Message?, any Error>
  {
    mapStream(
      messageStore.getMessageHoldingAttachment(conversationId, attachmentId: attachmentId)
    ) { row in
      try row.flatMap { try MessageMapper.toDomainModelsWithAttachments([$0]).first }
    }
  }

  public func positionOf(conversationId: String, messageId: String) async throws -> Int? {
    try await messageStore.positionOf(conversationId: conversationId, messageId: messageId)
  }

  public func getUnreadAnchor(conversationId: String, currentUserId: String) async throws
    -> UnreadAnchor?
  {
    try await messageStore.getUnreadAnchor(
      conversationId: conversationId, currentUserId: currentUserId
    ).map { UnreadAnchor(firstMessageId: $0.id, count: $0.count) }
  }

  public func resolveQuoted(conversationId: String, refs: Set<MessageRef>) async throws
    -> [MessageRef: String]
  {
    // The store matches the wire id; the sender is matched here, since two senders may hold the
    // same wire id.
    let wanted = Array(Set(refs.map(\.wireId)))
    var found: [MessageRef: String] = [:]
    for start in stride(from: 0, to: wanted.count, by: Self.existingIdsChunk) {
      let chunk = Array(wanted[start..<min(start + Self.existingIdsChunk, wanted.count)])
      for row in try await messageStore.resolveWireIds(
        conversationId: conversationId, wireIds: chunk)
      {
        let ref = MessageRef(senderId: row.senderId, wireId: row.wireId)
        if refs.contains(ref) { found[ref] = row.id }
      }
    }
    return found
  }

  public func getSearchablePage(
    conversationId: String, afterTimestamp: Int64, afterId: String, limit: Int
  ) async throws -> [SearchableMessage] {
    try await messageStore.getSearchablePage(
      conversationId: conversationId, afterTimestamp: afterTimestamp, afterId: afterId,
      limit: limit
    ).map { SearchableMessage(id: $0.id, content: $0.content, timestamp: $0.timestamp) }
  }

  public func getMessage(messageId: String) async throws -> Message? {
    guard let entity = try await messageStore.getMessageById(messageId) else { return nil }
    return try MessageMapper.toDomainModel(entity)
  }

  public func findMessage(senderDid: String, wireId: String) async throws -> Message? {
    guard
      let entity = try await messageStore.findBySenderAndWireId(
        senderDid: senderDid, wireId: wireId)
    else { return nil }
    return try MessageMapper.toDomainModel(entity)
  }

  // MARK: - Receipts

  /// Confirms stored messages back to whoever sent them (`docs/protocols/whistles.md`, "Messages,
  /// receipts and the ratchet").
  ///
  /// Deliberately unremarkable: the receipt travels the same pairwise channel and the same
  /// envelope shape as a chat message. The only asymmetry is failure: a chat message that cannot
  /// be sent becomes `failed` and joins the outbox, while a receipt that cannot be sent is simply
  /// dropped. There is nothing to retry against: the sender re-sends nothing and the message is
  /// already stored here. A lost receipt is not recovered: that message stays on a single tick
  /// forever, because the next receipt names the next id, not this one. Phase 1 accepts that: the
  /// cost is a glyph. So one attempt, no queue, no throw but `CancellationError`, and debug-level
  /// logs: the caller is the message-persistence path and must not learn that any of this went
  /// wrong.
  ///
  /// It packs on an open Navia only (`NaviaManager.packRoutedIfOpen(_:from:to:)`), unlike the
  /// chat send paths, which open Navia on demand: it runs inside the inbound dispatch stage for
  /// every stored message, chat and whistle alike, and must never reopen Navia behind the app
  /// lock. A receipt that finds Navia closed is dropped like one that finds the socket down.
  public func sendDeliveredReceipt(conversationId: String, senderDid: String, ids: [String])
    async throws
  {
    if ids.isEmpty || AndroidText.isBlank(senderDid) { return }

    do {
      // Checked before packing: encryption we cannot put on the wire is wasted work, and unlike a
      // chat message there is no outbox to hand it to. Deliberately without the wait the send
      // paths make: this runs on the ordered inbound path, where every message behind this one
      // waits for it to return.
      guard let conversationEntity = try await conversationStore.getConversationById(conversationId)
      else {
        log.debug("No conversation - dropping a delivered receipt")
        return
      }

      let conversation = ConversationMapper.toDomainModel(conversationEntity)
      if conversation.status == .closed {
        // Same reasoning as `dispatch`: after a close the peer's thread DID may already be gone,
        // so the frame would be encrypted for something that no longer routes. It also matters
        // for what it says: an encrypted frame leaving the whistle DID after a close tells a
        // mediator-side observer the source is still live on that pairing, which is exactly the
        // metadata a whistle exists to withhold.
        log.debug("Conversation is closed - dropping a delivered receipt")
        return
      }

      guard let ourDid = try await ourDidIn(conversation) else {
        log.debug("No DID of ours on this conversation - dropping a delivered receipt")
        return
      }

      // A whistle's or a mailbox's receipt goes on its own link and nowhere else; the link it
      // arrived on is up, or the receipt is dropped. Packed on an open Navia only, the same as
      // below. The wire checks the link and writes on the same one, and wakes none: a receipt is
      // not work a link should dial for.
      let onOwnLink = try await speaksOnOwnLink(conversation)
      if conversation.type == .whistle || onOwnLink {
        let written = try await whistleWire.sendUnconfirmed(
          whistleDid: ourDid, to: senderDid,
          envelope: try deliveredEnvelope(from: ourDid, to: senderDid, ids: ids),
          openNavia: false)
        if !written { log.debug("The whistle link is down - dropping a delivered receipt") }
        return
      }

      if !webSocketRepository.isConnected {
        log.debug("Not connected - dropping a delivered receipt")
        return
      }

      // On an open Navia only, never the lazy pack: this runs inside the inbound dispatch stage,
      // and a handler still running when the app lock closes Navia would otherwise reopen the
      // store behind the lock.
      let packed = try await navia.packRoutedIfOpen(
        try deliveredEnvelope(from: ourDid, to: senderDid, ids: ids), from: ourDid, to: senderDid)
      // Not waited for: this runs on the ordered inbound path, and a receipt that goes unanswered
      // is dropped like one that finds the socket down
      try await webSocketRepository.sendRoutedUnconfirmed(packed)
    } catch is CancellationError {
      // The socket's task is going away. The rows are already committed; only the courtesy frame
      // is lost, and swallowing the cancellation here would outlive the disconnect.
      throw CancellationError()
    } catch is NaviaClosedError {
      // The app lock or a logout closed Navia while this handler ran. Dropped like a receipt that
      // finds the socket down: the message is stored either way.
      log.debug("Navia closed - dropping a delivered receipt")
    } catch {
      // Debug, and without the error: a receipt that never lands costs the sender a tick mark,
      // not a message, and this runs on the receive path of every single message.
      log.debug("Could not send a delivered receipt")
    }
  }

  /// The DID this device speaks as inside `conversation`.
  ///
  /// A group conversation lists every member as a participant, so `isCurrentUser` is not what
  /// picks ours out there: the member table is the only record of which group DID is ours.
  func ourDidIn(_ conversation: Conversation) async throws -> String? {
    switch conversation.type {
    case .group:
      return try await groupRepository.getOurGroupDid(groupId: conversation.id)
    case .direct, .whistle:
      return conversation.participants.first(where: \.isCurrentUser)?.userId
    // A placeholder, not a DID: the mediator never hears of it
    case .noteToSelf:
      return nil
    }
  }

  /// The DIDComm envelope for a `delivered` receipt.
  ///
  /// Built by hand for the same reason `chatEnvelope` is: both pack variants re-parse whatever
  /// string they are handed, so the `id` and `type` have to be ours explicitly. `body` is a JSON
  /// object here rather than a string: the pack renders it to its JSON text and Navia turns a body
  /// that parses as JSON back into an object on the wire (`docs/protocols/whistles.md`, "Messages,
  /// receipts and the ratchet").
  private func deliveredEnvelope(from: String, to: String, ids: [String]) throws -> String {
    var body = JSONObject()
    body[Self.fieldIDs] = .array(JSONArray(ids))
    var envelope = JSONObject()
    // A fresh id: the receipt is its own message, and the ids it confirms live in the body.
    envelope.put(Self.fieldID, WireLimits.newID())
    envelope.put(Self.fieldType, DIDCommType.delivered.rawValue)
    envelope.put(Self.fieldFrom, from)
    envelope[Self.fieldTo] = .array(JSONArray([to]))
    envelope[Self.fieldBody] = .object(body)
    return try Self.text(of: envelope)
  }

  public func searchMessages(query: String) async throws -> [Message] {
    try MessageMapper.toDomainModels(try await messageStore.searchMessages(query))
  }

}

/// The note to self is gone right after it was created.
struct NoteToSelfMissingError: Error, Sendable, Hashable, CustomStringConvertible {
  var description: String { "Note to self is missing after it was created" }
}

/// An envelope org.json cannot write, where its `toString()` returns null.
struct UnwritableEnvelopeError: Error, Sendable, Hashable, CustomStringConvertible {
  var description: String { "Envelope could not be written" }
}

/// What a send puts on the wire.
enum Payload {
  /// The text in the message's `content`.
  case text

  /// The descriptor of the message's uploaded items (`docs/protocols/attachments.md`, "On the
  /// device" step 4).
  case attachments
}

/// The envelope each member of a group gets.
enum GroupEnvelopes {
  /// One envelope for every member: a text.
  case same(String)

  /// An attachment message: `descriptor` to the members `payload` names, `fallback` to the others.
  case byMember(
    descriptor: String, fallback: String, payload: AttachmentPayload,
    rootOf: [CodeUnitKey: String] = [:])

  /// The envelope of `recipientDid`.
  func envelope(for recipientDid: String) -> String {
    switch self {
    case .same(let envelope): envelope
    case .byMember(let descriptor, let fallback, let payload, let rootOf):
      // A device of a member takes what its root takes
      payload.takesDescriptor(rootOf[CodeUnitKey(recipientDid)] ?? recipientDid)
        ? descriptor : fallback
    }
  }
}

/// What a conversation delete hands on from its transaction to the work after the commit.
struct DeletedConversation {
  let ourDid: String?
  /// The peer DIDs no other conversation lists: what the chat's pay marks name besides ours.
  let forgottenPeerDids: [String]
  let attachmentFiles: [String]
  let pickedSources: [String]
  /// Whether a `chat-delete` for the peer was queued in the same transaction.
  var chatDeleteQueued = false
}

extension Message {
  /// The message with `status`: Kotlin's `copy(status = ...)`.
  func with(status: MessageStatus) -> Message {
    var copy = self
    copy.status = status
    return copy
  }

  /// The message with `content`: Kotlin's `copy(content = ...)`.
  func with(content: String) -> Message {
    var copy = self
    copy.content = content
    return copy
  }
}
