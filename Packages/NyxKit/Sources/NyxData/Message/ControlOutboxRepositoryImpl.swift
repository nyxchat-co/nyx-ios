import Foundation
import NyxCallProtocol
import NyxDomain
import NyxFoundation
import NyxNavia
import NyxPersistence
import NyxProtocol
import os

/// `ControlOutboxRepository` over the stores and the `ControlWire`: nyx-android's
/// `ControlOutboxRepositoryImpl`.
///
/// ## One row, one owed state
/// A `CONFIRM` row owes the peer of a direct chat one `contact-confirm`; the proof is kept in its
/// payload and sent as stored. A chat that is no longer an active direct one, a recipient who is no
/// longer its peer and a payload that does not read end the row.
///
/// A `TIMER` row is a dirty flag keyed by chat and recipient. `flush()` builds the frame from the
/// chat's stored timer at that moment, under a fresh message id, so a lifetime changed twice while
/// a recipient was offline costs it one frame with the last value. The row goes only when the
/// mediator ACKed and `queued_at` is still what the pass read
/// (`MessageControlOutboxStore.removeIfUnchanged`): a change queued while the frame was in flight
/// stays owed.
///
/// A `PROFILE_NAME` row says "recipient R is owed our current display name", from a direct chat or
/// from a group under our group DID, and a `GROUP_NAME` row "R is owed the name of this group",
/// which only its creator sends. Both are built from the account and the conversation when they go
/// out, and both end when the chat is blocked or its party changed.
///
/// A `REACTION` row says "recipient R is owed our reaction to this message as it stands", a `PIN`
/// row "R is owed the pin on this message as it stands" and an `EDIT` row "R is owed the text this message of ours holds now". `flush()` reads the reaction
/// row, or the message, at that moment, so two taps or two edits while a recipient was offline cost
/// it one frame with the last value; a message that is gone, deleted or no longer ours under our DID
/// in the chat ends the row. Both are written with the local change in one transaction (`react`,
/// `editMessage`), and nothing is packed before it commits.

/// A `DELETE` row says "recipient R is owed the delete of this message of ours". Its frame lists the
/// ids of every row the recipient is owed in the chat, up to `MessageDeleteBody.maxIds` to a frame,
/// and the rows go after its ACK; one queued meanwhile for the same message stays
/// (`removeIfUnchanged`). A replayed delete is harmless: the receiver finds the message erased and
/// changes nothing.
///
/// A `chat-delete` row (`ChatDeleteOutboxRecord`) owes the peer of a direct chat we deleted for
/// everyone one request. It is kept in a table of its own, since the conversation, and with it
/// every row above, is gone when the frame is sent; the row holds the two DIDs the frame needs. The
/// mediator taking the frame, a refusal, and a pair with no session all end it, and a row older than
/// `maxAgeMs` is dropped. Its frame goes first in a pass.
///
/// ## Bounded retries
/// A row gets `maxAttempts` sends per process. An attempt is spent when a send is made and given
/// back when the answer says nothing about the row (no ratchet session yet, no connection), so a
/// recipient that never answers costs a bounded number of frames and the next process starts over.
/// A row older than `maxAgeMs` is dropped: a peer offline for a month has long since moved on, and
/// the chat's next message carries the timer anyway.
///
/// ## Chats with a mailbox of their own
/// At Maximum a chat speaks from its own mailbox, and writing several of them at once would tell
/// the mediator they belong to one phone (`IsolatedMailboxes`). What such a chat owes therefore
/// leaves only behind a frame to the same chat (`frameWent(to:)`), once its own link is up (the
/// rows queued by then, `flush(from:authenticatedAt:)`), or right after the person did something in
/// it, which alone may bring the link up (`flush(actedIn:)`). No pass of the main connection, of
/// another chat or of a new session writes to it, and a row queued while the link is up waits for
/// the next of these.
///
/// ## Why it never sleeps
/// A mediator that rate-limits ends the pass. Waiting out its `retry_after` here would hold every
/// other row behind one, and the next connect or session-ready runs the pass again.
///
/// ## A request is not lost
/// A `flush()` that finds a pass running leaves its request, and the pass that holds the run
/// goes again for it. A pass that is cancelled hands a request left behind it to a task of its
/// own, so the caller that left it still gets its pass.
public final class ControlOutboxRepositoryImpl: ControlOutboxRepository, GroupCallOutbox,
  PeerFrameFollower
{
  /// Sends a row gets per process before a pass leaves it alone.
  static let maxAttempts = 5

  /// The kinds a pass sends row by row, in the order it sends them. `DELETE` rows go first, grouped
  /// per recipient (`flushDeletes`); a row of any other kind is no concern of this pass and is not
  /// counted as owed.
  private static let sendOrder: [ControlOutboxKind] = [
    .gcallStart, .edit, .reaction, .pin, .timer, .confirm, .merge, .profileName, .groupName,
    .profileAvatar, .groupAvatar, .gcallEnd, .gcallRingKey, .devices, .spare,
  ]

  /// The kinds a recipient is owed but nothing wakes its phone for: a name or a picture, ours or a
  /// group's. A plain pass leaves them queued; they go in a pass that follows a frame to the same
  /// recipient (`frameWent(to:)`), and a row of them never ages out.
  private static let quietKinds: Set<String> = [
    ControlOutboxKind.profileName.rawValue, ControlOutboxKind.groupName.rawValue,
    ControlOutboxKind.profileAvatar.rawValue, ControlOutboxKind.groupAvatar.rawValue,
    ControlOutboxKind.gcallEnd.rawValue, ControlOutboxKind.gcallRingKey.rawValue,
    ControlOutboxKind.devices.rawValue, ControlOutboxKind.spare.rawValue,
  ]

  /// How long a row stays owed: 31 days.
  static let maxAgeMs: Int64 = 31 * 24 * 60 * 60 * 1_000

  /// A group call's start or end is moot once its room is gone: the mediator keeps one 12 hours.
  static let groupCallMaxAgeMs = GroupCallLimits.roomLifetimeMs

  private let conversationStore: ConversationStore
  private let messageStore: MessageStore
  private let outboxStore: MessageControlOutboxStore
  private let groupMemberStore: GroupMemberStore
  private let accountStore: AccountStore
  private let chatDeletes: ChatDeleteOutboxStore
  private let transaction: any DatabaseTransactionRunner
  private let devices: DeviceDirectory?
  private let isolated: any IsolatedMailboxes
  private let wire: any ControlWire
  /// Whether a frame from our DID to a recipient waits for a session.
  private let awaits: @Sendable (_ from: String, _ to: String) async throws -> Bool
  private let removePacked: @Sendable (String) async throws -> Void
  private let clock: any NyxClock
  /// Draws the times of our ring keys.
  private let draw: @Sendable (ClosedRange<Int64>) -> Int64
  private let log: NyxLog

  /// The pass bookkeeping: whether a pass holds the run, whether a request waits for another, and
  /// the sends spent per row in this process, keyed by `keyOf`.
  ///
  /// `released` holds the recipients whose quiet rows the next pass may send, each with the number
  /// of the release that put it there. A pass takes the map at its start and removes the entries
  /// still at the number it saw when it ends, so a release made during the pass survives it.
  /// `immediate` holds the quiet rows owed at once (a handshake name, a new member's group info, a
  /// reset-owed name); a row stays there until it is ACKed, refused or moot.
  private struct State: Sendable {
    var running = false
    var requested = false
    /// The mailboxes whose link came up since the last pass, and when each authenticated: the pass
    /// sends what was owed from them by then.
    var mailboxes: [String: Int64] = [:]
    /// The pairs of a mailbox that got a session since the last pass.
    var sessions: Set<RatchetPair> = []
    var releases = 0
    var released: [String: Int] = [:]
    /// The chats the person did something in since the last pass, by conversation id, or by our DID
    /// for a chat that is gone; numbered as `released` is.
    var acted: [String: Int] = [:]
    var immediate: Set<CodeUnitKey> = []
    /// When the mediator took the start of a call, by call and recipient (`startKey`).
    var startsTaken: [String: Int64] = [:]
    /// The calls this process started and has not told the end of. The start of any other is not
    /// sent: it would ring for a call this phone is no longer in.
    var startedCalls: Set<String> = []
    var attempts: [CodeUnitKey: Int] = [:]
    /// The revision of each group's name and picture our other devices were last told of. One lost
    /// with the process is told again, and changes nothing there.
    var told: [CodeUnitKey: Int64] = [:]
    /// The peer devices a `chat-delete` has reached while its row waits for the others.
    var chatDeletesDelivered: Set<CodeUnitKey> = []
    /// Who waits until no pass runs and none is asked for.
    var idleWaiters: [CheckedContinuation<Void, Never>] = []

    var isAsked: Bool {
      requested || !mailboxes.isEmpty || !sessions.isEmpty || !released.isEmpty
    }
  }

  private let state = OSAllocatedUnfairLock(initialState: State())
  private let syncRecorder = OSAllocatedUnfairLock<(any SyncRecording)?>(initialState: nil)
  private let groupStartRings = OSAllocatedUnfairLock<GroupStartRings?>(initialState: nil)
  private let ringKeys = OSAllocatedUnfairLock<GroupRingKeyStore?>(initialState: nil)

  /// What hears of the group calls this phone started.
  public struct GroupStartRings: Sendable {
    /// The mediator took a `gcall-start`: the group, the call, our group DID, the member's DID and
    /// when the start was queued.
    let started:
      @Sendable (
        _ groupId: String, _ callId: String, _ ourRoot: String, _ recipient: String,
        _ queuedAt: Int64
      ) -> Void
    /// The call ended with nobody else in it, and its ends are queued.
    let ended: @Sendable (_ callId: String) -> Void

    public init(
      started: @escaping @Sendable (String, String, String, String, Int64) -> Void,
      ended: @escaping @Sendable (String) -> Void
    ) {
      self.started = started
      self.ended = ended
    }
  }

  /// The kinds the person writes and the other devices of the account file as sent: a frame of one
  /// that the mediator took is told to them (`SyncRecording.sent`).
  private static let syncedKinds: Set<String> = [
    ControlOutboxKind.reaction.rawValue, ControlOutboxKind.pin.rawValue,
    ControlOutboxKind.edit.rawValue, ControlOutboxKind.timer.rawValue,
    ControlOutboxKind.delete.rawValue, ControlOutboxKind.groupName.rawValue,
    ControlOutboxKind.groupAvatar.rawValue, ControlOutboxKind.gcallStart.rawValue,
  ]

  public convenience init(
    conversationStore: ConversationStore, messageStore: MessageStore,
    outboxStore: MessageControlOutboxStore, groupMemberStore: GroupMemberStore,
    accountStore: AccountStore,
    chatDeletes: ChatDeleteOutboxStore, transaction: any DatabaseTransactionRunner,
    wire: any ControlWire, devices: DeviceDirectory, isolated: any IsolatedMailboxes,
    navia: @escaping @Sendable () -> NaviaManager, clock: any NyxClock = SystemClock()
  ) {
    self.init(
      conversationStore: conversationStore, messageStore: messageStore, outboxStore: outboxStore,
      groupMemberStore: groupMemberStore, accountStore: accountStore, chatDeletes: chatDeletes,
      transaction: transaction, wire: wire, devices: devices, isolated: isolated,
      removePacked: { id in
        try await navia().removeIfOpen(category: MessageRepositoryImpl.backupCategory, key: id)
      },
      awaits: { from, to in try await navia().awaitsRatchetSession(from: from, to: to) },
      clock: clock, log: NyxLog(.chat))
  }

  init(
    conversationStore: ConversationStore, messageStore: MessageStore,
    outboxStore: MessageControlOutboxStore, groupMemberStore: GroupMemberStore,
    accountStore: AccountStore,
    chatDeletes: ChatDeleteOutboxStore, transaction: any DatabaseTransactionRunner,
    wire: any ControlWire, devices: DeviceDirectory? = nil,
    isolated: any IsolatedMailboxes = NoIsolatedMailboxes(),
    removePacked: @escaping @Sendable (String) async throws -> Void,
    awaits: @escaping @Sendable (_ from: String, _ to: String) async throws -> Bool = { _, _ in
      false
    },
    clock: any NyxClock, log: NyxLog,
    draw: @escaping @Sendable (ClosedRange<Int64>) -> Int64 = { Int64.random(in: $0) }
  ) {
    self.draw = draw
    self.awaits = awaits
    self.devices = devices
    self.conversationStore = conversationStore
    self.messageStore = messageStore
    self.outboxStore = outboxStore
    self.groupMemberStore = groupMemberStore
    self.accountStore = accountStore
    self.chatDeletes = chatDeletes
    self.transaction = transaction
    self.wire = wire
    self.isolated = isolated
    self.removePacked = removePacked
    self.clock = clock
    self.log = log
  }

  public func setChatTimer(conversationId: String, secs: Int) async throws -> TimerChange {
    if secs != 0 && !(ChatTimerCodec.minSecs...ChatTimerCodec.maxSecs).contains(secs) {
      return .refused
    }
    let change: TimerChange = try await transaction { [self] in
      guard let entity = try await conversationStore.getConversationById(conversationId) else {
        return .refused
      }
      let conversation = ConversationMapper.toDomainModel(entity)
      guard let party = try await partyOf(conversation) else { return .refused }
      if conversation.disappearSecs == secs { return .unchanged }
      let nextRev = conversation.disappearRev + 1
      if nextRev > ChatTimerCodec.maxRev { return .refused }
      let moved = try await conversationStore.updateDisappear(
        conversationId: conversationId, secs: secs, rev: nextRev,
        expectedSecs: conversation.disappearSecs, expectedRev: conversation.disappearRev)
      if moved == 0 { return .refused }

      let now = clock.currentTimeMillis
      try await messageStore.insertNewMessage(
        MessageControlOps.systemLine(
          conversationId: conversationId,
          content: SystemLineCodec.timerContent(secs: secs, byDid: party.ourDid), at: now))
      for recipient in party.recipients {
        try await queue(
          .timer, conversationId: conversationId, recipient: recipient, now: now)
      }
      return .changed
    }
    if case .changed = change { acted(in: conversationId) }
    return change
  }

  public func react(messageId: String, emoji: String) async throws -> ReactionOutcome {
    if !EmojiRules.isValid(emoji) { return .refused }
    // Runs to the end whatever happens to the caller, as Android's `NonCancellable` does
    return try await Task { [self] () async throws -> ReactionOutcome in
      let outcome: ReactionOutcome = try await transaction { [self] in
        guard let target = try await messageStore.getMessageById(messageId),
          let entity = try await conversationStore.getConversationById(target.conversationId)
        else { return .refused }
        let conversation = ConversationMapper.toDomainModel(entity)
        guard ReactionRules.canReact(try MessageMapper.toDomainModel(target), in: conversation),
          let party = try await partyOf(conversation)
        else { return .refused }

        let current = try await messageStore.getReaction(
          messageId: target.id, reactorDid: party.ourDid)
        let next = ReactionRules.after(current: current?.emoji, tapped: emoji)
        let now = clock.currentTimeMillis
        // Strictly above our last counter on this message, so the newest tap wins at the receiver
        let at = max(now, (current?.at ?? 0) + 1)
        // A removal keeps the row with a null emoji: it is what the frame is built from
        try await messageStore.upsertReaction(
          MessageReactionRecord(
            messageId: target.id, reactorDid: party.ourDid, emoji: next, at: at))
        for recipient in party.recipients {
          try await queue(
            .reaction, conversationId: target.conversationId,
            targetSenderDid: target.wireSenderId, targetWireId: target.wireId,
            recipient: recipient, now: now)
        }
        return next == nil ? .removed : .set
      }
      try await actedOnMessage(messageId)
      return outcome
    }.value
  }

  public func setPin(messageId: String, until: Int64?) async throws -> PinOutcome {
    // Runs to the end whatever happens to the caller, as `react` does
    return try await Task { [self] () async throws -> PinOutcome in
      let outcome: PinOutcome = try await transaction { [self] in
        guard let target = try await messageStore.getMessageById(messageId),
          let entity = try await conversationStore.getConversationById(target.conversationId)
        else { return .refused }
        let conversation = ConversationMapper.toDomainModel(entity)
        guard until != nil || PinRules.canUnpin(in: conversation) else { return .refused }
        guard let party = try await partyOf(conversation) else { return .refused }
        let current = try await messageStore.getPin(messageId: target.id)
        let isPinned = current?.until != nil
        if until != nil {
          // One of ours that waits for the other side reads as sent, and the peer keeps a pin that
          // comes before its message
          let stored = try MessageMapper.toDomainModel(target)
          let shown = stored.status == .sending ? stored.with(status: .sent) : stored
          guard PinRules.canPin(shown, in: conversation) else { return .refused }
        } else if !isPinned {
          return .refused
        }
        let now = clock.currentTimeMillis
        // Strictly above our last counter on this message, so the newest choice wins at the
        // receiver
        let at = max(now, (current?.at ?? 0) + 1)
        guard
          try await MessageControlOps.applyPin(
            messageStore: messageStore, target: target, actorDid: party.ourDid, until: until,
            at: at, now: now)
        else { return .refused }
        for recipient in party.recipients {
          try await queue(
            .pin, conversationId: target.conversationId, targetSenderDid: target.wireSenderId,
            targetWireId: target.wireId, recipient: recipient, now: now)
        }
        return until == nil ? .unpinned : .pinned
      }
      try await actedOnMessage(messageId)
      return outcome
    }.value
  }

  public func editMessage(
    messageId: String, text: String, linkPreview: LinkPreview?, mentions: [Mention]
  ) async throws -> EditOutcome {
    let clean = MessageText.withoutNul(text)
    if !MessageText.hasText(clean) || MessageText.isOverChatBudget(clean) { return .invalid }
    // Runs to the end whatever happens to the caller, as Android's `NonCancellable` does
    return try await Task { [self] () async throws -> EditOutcome in
      let outcome = try await transaction { [self] () async throws -> EditOutcome in
        guard let row = try await messageStore.getMessageById(messageId),
          let entity = try await conversationStore.getConversationById(row.conversationId)
        else { return .refused }
        let conversation = ConversationMapper.toDomainModel(entity)
        guard let party = try await partyOf(conversation) else { return .refused }
        // Ours under the DID we have in the chat now: after a rejoin an older row sits under the
        // DID we left from, which the peers would refuse
        let isOurs =
          KotlinText.equals(row.wireSenderId, party.ourDid)
          && KotlinText.equals(row.wireId, row.id)
        guard
          EditRules.canEdit(try MessageMapper.toDomainModel(row), in: conversation, isOwn: isOurs)
        else { return .refused }
        if KotlinText.equals(clean, row.content) { return .unchanged }

        // A preview read back from the database has no picture in hand: it is in its own table
        var preview = linkPreview.flatMap {
          LinkPreviewCodec.containsCodeUnits(clean, $0.url) ? $0 : nil
        }
        if let held = preview, held.thumb == nil, held.hasThumb,
          let thumb = try await messageStore.thumbOf(messageId: row.id)
        {
          preview = held.withThumb([UInt8](thumb))
        }
        let now = clock.currentTimeMillis
        // Strictly above the last edit, so the newest edit wins at the receiver
        let at = max(now, (row.editedAt ?? 0) + 1)
        let edit = MessageEditBody(
          id: row.wireId, at: at, text: clean, linkPreview: preview,
          mentions: MentionsCodec.validated(mentions, text: clean))
        guard
          try await MessageControlOps.applyEdit(
            messageStore: messageStore, target: row, authorDid: party.ourDid, edit: edit)
        else { return .refused }
        for recipient in try await editRecipients(conversation, row, party) {
          try await queue(
            .edit, conversationId: row.conversationId, targetSenderDid: row.wireSenderId,
            targetWireId: row.wireId, recipient: recipient, now: now)
        }
        return .edited
      }
      if outcome == .edited {
        // Best effort, and not the transaction's: the old text is in Navia's store only while
        // Navia is open
        try? await removePacked(messageId)
        try await actedOnMessage(messageId)
      }
      return outcome
    }.value
  }

  /// Who is owed the edit of `row`. A direct chat has its peer. A group owes the recipients the
  /// message was sent to who are members now: a member who joined later never had it, and one who
  /// left keeps their copy. A message still `SENDING` has no recipient rows until its send claims
  /// them, so every current member is owed it (its retry carries the new text anyway).
  private func editRecipients(_ conversation: Conversation, _ row: MessageRecord, _ party: Party)
    async throws -> [String]
  {
    if conversation.type != .group { return party.recipients }
    let sentTo = try await messageStore.getRecipients(row.id).map(\.recipientDid)
    if sentTo.isEmpty && KotlinText.equals(row.status, MessageStatus.sending.rawValue) {
      return party.recipients
    }
    return party.recipients.filter { member in
      sentTo.contains { KotlinText.equals($0, member) }
    }
  }

  public func owePeerTimer(ourDid: String, peerDid: String) async throws {
    try await transaction { [self] in
      let now = clock.currentTimeMillis
      for entity in try await conversationStore.findAnyConversationCandidates(peerDid) {
        // A chat whose lifetime was never set has nothing to tell
        if entity.disappearRev <= 0 { continue }
        let conversation = ConversationMapper.toDomainModel(entity)
        if conversation.type != .direct { continue }
        guard let party = try await partyOf(conversation),
          KotlinText.equals(party.ourDid, ourDid),
          party.recipients.contains(where: { KotlinText.equals($0, peerDid) })
        else { continue }
        try await queue(.timer, conversationId: conversation.id, recipient: peerDid, now: now)
      }
    }
  }

  /// The revision of a change made here to a name or picture held under `stored`.
  private func nextProfileRev(_ stored: Int64) -> Int64? {
    let now = clock.currentTimeMillis
    return ProfileCodec.nextRev(stored: Revisions.held(stored, now: now), nowMs: now)
  }

  public func setDisplayName(_ name: String) async throws -> Bool {
    // Runs to the end whatever happens to the caller, as Android's `NonCancellable` does
    let outcome = try await Task { [self] () async throws -> (ok: Bool, renamed: Bool) in
      let outcome = try await transaction { [self] () async throws -> (ok: Bool, renamed: Bool) in
        let account = try await accountStore.get()
        if account?.displayName.map({ KotlinText.equals($0, name) }) == true {
          return (true, false)
        }
        guard let rev = nextProfileRev(account?.nameRev ?? 0) else { return (false, false) }
        try await writeOwnName(name, rev: rev)

        let now = clock.currentTimeMillis
        let chats =
          try await conversationStore.getConversationsByType(ConversationType.direct.rawValue)
          + conversationStore.getConversationsByType(ConversationType.group.rawValue)
        for entity in chats where !entity.blocked {
          guard let party = try await partyOf(ConversationMapper.toDomainModel(entity)) else {
            continue
          }
          for recipient in party.recipients {
            try await queue(
              .profileName, conversationId: entity.id, recipient: recipient, now: now)
          }
        }
        return (true, true)
      }
      // Told in the same task: the screen's end would otherwise lose what our devices are owed
      if outcome.renamed {
        await syncRecorder.withLock { $0 }?.settingsChanged(name: name, level: nil)
      }
      return outcome
    }.value
    return outcome.ok
  }

  /// Takes the name another device of ours set: all that a rename made here does but the frames to
  /// the contacts, which that device owes. `rev` is its profile revision, nil from an app that does
  /// not say. False when the name held here is newer.
  public func takeDisplayName(_ name: String, rev: Int64?) async throws -> Bool {
    try await transaction { [self] in
      let held = Revisions.held(
        try await accountStore.get()?.nameRev ?? 0, now: clock.currentTimeMillis)
      if let rev, rev < held { return false }
      try await writeOwnName(name, rev: rev.map { max($0, held) })
      return true
    }
  }

  /// Our name, its revision when there is one, and the rows that show us in the groups we are in.
  private func writeOwnName(_ name: String, rev: Int64?) async throws {
    try await accountStore.setDisplayName(name)
    if let rev { try await accountStore.setNameRev(rev) }
    // A roster lets its sender rename themselves with no revision, so a stale self row would revert
    // the name at every member
    try await groupMemberStore.setOurName(name)
    for groupId in try await groupMemberStore.getOurGroups() {
      guard let group = try await conversationStore.getConversationById(groupId),
        let ourGroupDid = try await groupMemberStore.getOurGroupDid(groupId: groupId)
      else { continue }
      try await MessageControlOps.renameParticipant(
        conversationStore: conversationStore, conversation: group, did: ourGroupDid, name: name)
    }
  }

  public func renameGroup(groupId: String, name: String) async throws -> Bool {
    let clean = DisplayNameSanitizer.sanitize(name)
    if AndroidText.isBlank(clean) { return false }
    // Runs to the end whatever happens to the caller, as `setDisplayName` does
    return try await Task { [self] () async throws -> Bool in
      let queued: [CodeUnitKey]? = try await transaction { [self] in
        guard let entity = try await conversationStore.getConversationById(groupId),
          KotlinText.equals(entity.type, ConversationType.group.rawValue),
          let party = try await partyOf(ConversationMapper.toDomainModel(entity)),
          try await weCreated(groupId),
          entity.displayName.map({ !KotlinText.equals($0, clean) }) ?? true,
          let rev = nextProfileRev(entity.nameRev)
        else { return nil }

        let now = clock.currentTimeMillis
        try await conversationStore.setGroupName(conversationId: groupId, name: clean, rev: rev)
        try await messageStore.insertNewMessage(
          MessageControlOps.systemLine(
            conversationId: groupId,
            content: SystemLineCodec.groupNameContent(byDid: party.ourDid, now: clean), at: now))
        var keys: [CodeUnitKey] = []
        for recipient in party.recipients {
          keys.append(
            try await queue(.groupName, conversationId: groupId, recipient: recipient, now: now))
        }
        return keys
      }
      // The creator's own change shows a line in every member's chat, so it goes at once and not
      // behind the next frame
      guard let queued else { return false }
      oweAtOnce(queued)
      acted(in: groupId)
      return true
    }.value
  }

  public func owePeerProfile(conversationId: String, handshake: Bool) async throws {
    let queued: [CodeUnitKey] = try await transaction { [self] in
      guard let entity = try await conversationStore.getConversationById(conversationId),
        KotlinText.equals(entity.type, ConversationType.direct.rawValue), !entity.blocked,
        let party = try await partyOf(ConversationMapper.toDomainModel(entity))
      else { return [] }
      let account = try await accountStore.get()
      let now = clock.currentTimeMillis
      var keys: [CodeUnitKey] = []
      for recipient in party.recipients {
        if (account?.nameRev ?? 0) > 0 {
          keys.append(
            try await queue(
              .profileName, conversationId: conversationId, recipient: recipient, now: now))
        }
        if (account?.avatarRev ?? 0) > 0 {
          keys.append(
            try await queue(
              .profileAvatar, conversationId: conversationId, recipient: recipient, now: now))
        }
      }
      return keys
    }
    if handshake { oweAtOnce(queued) }
  }

  public func owePeerProfile(ourDid: String, peerDid: String) async throws {
    let queued: [CodeUnitKey] = try await transaction { [self] in
      var keys: [CodeUnitKey] = []
      let account = try await accountStore.get()
      let nameRev = account?.nameRev ?? 0
      let avatarRev = account?.avatarRev ?? 0
      let now = clock.currentTimeMillis
      for entity in try await conversationStore.findAnyConversationCandidates(peerDid) {
        let conversation = ConversationMapper.toDomainModel(entity)
        if conversation.blocked { continue }
        guard let party = try await partyOf(conversation),
          KotlinText.equals(party.ourDid, ourDid),
          party.recipients.contains(where: { KotlinText.equals($0, peerDid) })
        else { continue }
        if nameRev > 0 {
          keys.append(
            try await queue(
              .profileName, conversationId: conversation.id, recipient: peerDid, now: now))
        }
        if conversation.type == .direct, avatarRev > 0 {
          keys.append(
            try await queue(
              .profileAvatar, conversationId: conversation.id, recipient: peerDid, now: now))
        }
        if conversation.type == .group, try await weCreated(conversation.id) {
          if conversation.nameRev > 0 {
            keys.append(
              try await queue(
                .groupName, conversationId: conversation.id, recipient: peerDid, now: now))
          }
          if conversation.avatarRev > 0 {
            keys.append(
              try await queue(
                .groupAvatar, conversationId: conversation.id, recipient: peerDid, now: now))
          }
        }
      }
      return keys
    }
    oweAtOnce(queued)
  }

  /// Owes `recipient`, a device of a peer root in the chat `conversationId`, our signed device
  /// list. It goes behind the next frame to that device, never alone, and replaces an older list
  /// still queued for it. With `removal` the list dropped a removed device (`RemovalTelling`).
  public func oweDevices(
    conversationId: String, recipient: String, body: DevicesBody,
    removal: Int = RemovalTelling.none
  ) async throws {
    try await transaction { [self] in
      // A row that has not left yet still tells of the removal its list takes in
      let queued = try await outboxStore.removalOf(
        conversationId: conversationId, recipientDid: recipient)
      try await queue(
        .devices, conversationId: conversationId, recipient: recipient,
        now: clock.currentTimeMillis, payload: body.encoded().serialized(),
        removal: max(removal, queued ?? RemovalTelling.none))
    }
  }

  /// `oweDevices`, unless a row is queued for the recipient already: that one is current and may
  /// carry the bundle of a new device, which a list alone must not replace.
  public func oweDevicesUnlessQueued(
    conversationId: String, recipient: String, body: DevicesBody
  ) async throws {
    try await transaction { [self] in
      let queued = try await outboxStore.queuedAt(
        kind: ControlOutboxKind.devices.rawValue, conversationId: conversationId,
        targetSenderDid: "", targetWireId: "", recipientDid: recipient)
      guard queued == nil else { return }
      try await queue(
        .devices, conversationId: conversationId, recipient: recipient,
        now: clock.currentTimeMillis, payload: body.encoded().serialized())
    }
  }

  /// The `devices` row owed to `recipient` in `conversationId` is sent at once, not behind the next
  /// frame to it.
  ///
  /// - Returns: whether it left.
  @discardableResult
  public func releaseDevices(conversationId: String, recipient: String) async -> Bool {
    let key = "\(ControlOutboxKind.devices.rawValue)|\(conversationId)|||\(recipient)"
    oweAtOnce([CodeUnitKey(key)])
    do {
      _ = try await flush()
      // A pass that ran already sends it in its next round, which has to be waited for
      await idle()
      return try await outboxStore.queuedAt(
        kind: ControlOutboxKind.devices.rawValue, conversationId: conversationId,
        targetSenderDid: "", targetWireId: "", recipientDid: recipient) == nil
    } catch {
      log.warning("A list was not released (\(errorTypeName(error)))")
      return false
    }
  }

  /// Every `devices` row owed in `conversationId` is sent at once, and no row of another kind or
  /// chat moves with it: a linked device asked for the list of this chat.
  ///
  /// A row whose pair waits for a session is not sent: packing it would ask for one, which wakes a
  /// contact each time this is called. Nothing is marked to leave at once, so what is left stays
  /// quiet, and a removal's mark stays as it is.
  ///
  /// - Returns: the recipients whose list is still queued.
  public func releaseDevices(conversationId: String) async throws -> [String] {
    // Waits for a pass that runs, which would leave the answer below to guess what it does
    await idle()
    var open: [CodeUnitKey] = []
    for row in try await devicesRows(conversationId) {
      if let frame = try await frameFor(row), try await awaits(frame.from, row.recipientDid) {
        continue
      }
      open.append(keyOf(row))
    }
    if !open.isEmpty { try await runOnly(Set(open)) }
    let owed = try await devicesRows(conversationId)
    var seen: Set<CodeUnitKey> = []
    return owed.map(\.recipientDid).filter { seen.insert(CodeUnitKey($0)).inserted }
  }

  /// A pass that sends the rows `keys` name at once and no other row, run when no pass runs; what
  /// was asked for meanwhile runs after it.
  private func runOnly(_ keys: Set<CodeUnitKey>) async throws {
    while !state.withLock({ state in
      if state.running { return false }
      state.running = true
      return true
    }) {
      await idle()
    }
    let claim = Claim(
      full: true, mailboxes: [:], sessions: [], released: [:], acted: [:], only: keys)
    do {
      _ = try await MailboxReach.$current.withValue(nil) { try await runPass(claim) }
    } catch {
      state.withLock { $0.running = false }
      // A request left meanwhile has no runner now: a task of its own takes it
      Task { [self] in _ = try? await runPasses() }
      throw error
    }
    state.withLock { $0.running = false }
    _ = try await runPasses()
  }

  private func devicesRows(_ conversationId: String) async throws -> [MessageControlOutboxRecord] {
    try await outboxStore.getAll().filter {
      KotlinText.equals($0.kind, ControlOutboxKind.devices.rawValue)
        && KotlinText.equals($0.conversationId, conversationId)
    }
  }

  /// How many wait for the running pass to end, for the tests.
  var idleWaiterCount: Int { state.withLock { $0.idleWaiters.count } }

  private func idle() async {
    await withCheckedContinuation { continuation in
      let isIdle = state.withLock { state in
        if !state.running && !state.isAsked { return true }
        state.idleWaiters.append(continuation)
        return false
      }
      if isIdle { continuation.resume() }
    }
  }

  /// Wakes who waits in `idle`, unless a pass runs or one is still asked for.
  private func wakeIfIdle() {
    let waiters = state.withLock { state in
      if state.running || state.isAsked { return [CheckedContinuation<Void, Never>]() }
      defer { state.idleWaiters = [] }
      return state.idleWaiters
    }
    for waiter in waiters { waiter.resume() }
  }

  /// Owes `peerDid`, a root we hold chats with under `ourDid`, the spare bundle `spare`, in every
  /// such chat. It goes behind the next frame to the peer, and replaces an older one still queued.
  /// `ourDid` is the DID of this device, which is a device DID on a linked device: the chats are
  /// held under its root.
  ///
  /// - Returns: whether it is owed in any chat.
  @discardableResult
  public func oweSpare(ourDid: String, peerDid: String, spare: SpareBundle) async throws -> Bool {
    let ourRoot = try await devices.rootOf(ourDid)
    return try await transaction { [self] in
      let now = clock.currentTimeMillis
      var owed = false
      for entity in try await conversationStore.findAnyConversationCandidates(peerDid) {
        let conversation = ConversationMapper.toDomainModel(entity)
        guard !conversation.blocked, let party = try await partyOf(conversation),
          KotlinText.equals(party.ourDid, ourRoot),
          party.recipients.contains(where: { KotlinText.equals($0, peerDid) })
        else { continue }
        try await queue(
          .spare, conversationId: conversation.id, recipient: peerDid, now: now,
          payload: spare.encoded().serialized())
        owed = true
      }
      return owed
    }
  }

  public func oweGroupInfo(groupId: String, memberDids: [String]) async throws {
    let queued: [CodeUnitKey] = try await transaction { [self] in
      guard let entity = try await conversationStore.getConversationById(groupId),
        entity.nameRev > 0 || entity.avatarRev > 0, try await weCreated(groupId)
      else { return [] }
      let now = clock.currentTimeMillis
      var keys: [CodeUnitKey] = []
      for did in memberDids {
        if entity.nameRev > 0 {
          keys.append(
            try await queue(.groupName, conversationId: groupId, recipient: did, now: now))
        }
        if entity.avatarRev > 0 {
          keys.append(
            try await queue(.groupAvatar, conversationId: groupId, recipient: did, now: now))
        }
      }
      return keys
    }
    oweAtOnce(queued)
  }

  public func oweGroupCallStart(_ start: GroupCallStartBody) async throws {
    guard let payload = start.encoded().serialized() else { return }
    state.withLock { _ = $0.startedCalls.insert(start.callId) }
    try await transaction { [self] in
      guard let entity = try await conversationStore.getConversationById(start.groupId),
        KotlinText.equals(entity.type, ConversationType.group.rawValue),
        let party = try await partyOf(ConversationMapper.toDomainModel(entity))
      else { return }
      let now = clock.currentTimeMillis
      for recipient in party.recipients {
        try await queue(
          .gcallStart, conversationId: start.groupId, targetSenderDid: party.ourDid,
          targetWireId: start.callId, recipient: recipient, now: now, payload: payload)
      }
    }
    acted(in: start.groupId)
  }

  /// Whether a member got the start of `callId`, or may have: a row that was tried and stays was
  /// sent with no answer, and the mediator may have it. Asked after a flush.
  public func groupStartLeft(_ callId: String) async -> Bool {
    // A flush asked for while a pass ran returned without one of its own
    await idle()
    let prefix = "\(callId)|"
    if state.withLock({ $0.startsTaken.keys.contains { $0.hasPrefix(prefix) } }) { return true }
    // Rows that cannot be read are no proof that nobody was told
    guard let rows = try? await outboxStore.getAll() else { return true }
    return rows.contains { row in
      KotlinText.equals(row.kind, ControlOutboxKind.gcallStart.rawValue)
        && KotlinText.equals(row.targetWireId, callId)
        && state.withLock { ($0.attempts[keyOf(row)] ?? 0) > 0 }
    }
  }

  /// Owes the end of `callId` to every member who may have heard of it. A start that has not left
  /// goes with it: who never heard of the call is not told that it ended.
  public func oweGroupCallEnd(groupId: String, callId: String) async throws {
    // A pass that read the starts before sends no more of them
    state.withLock { _ = $0.startedCalls.remove(callId) }
    try await transaction { [self] in
      guard let entity = try await conversationStore.getConversationById(groupId),
        KotlinText.equals(entity.type, ConversationType.group.rawValue),
        let party = try await partyOf(ConversationMapper.toDomainModel(entity))
      else { return }
      let starts = try await outboxStore.getAll().filter {
        KotlinText.equals($0.kind, ControlOutboxKind.gcallStart.rawValue)
          && KotlinText.equals($0.conversationId, groupId)
          && KotlinText.equals($0.targetWireId, callId)
      }
      let now = clock.currentTimeMillis
      for recipient in party.recipients {
        if let start = starts.first(where: { KotlinText.equals($0.recipientDid, recipient) }) {
          let mayHaveLeft = state.withLock { ($0.attempts[keyOf(start)] ?? 0) > 0 }
          _ = try await drop(start)
          if !mayHaveLeft { continue }
        }
        try await queue(
          .gcallEnd, conversationId: groupId, targetSenderDid: party.ourDid, targetWireId: callId,
          recipient: recipient, now: now)
      }
    }
    acted(in: groupId)
    groupStartRings.withLock { $0 }?.ended(callId)
  }

  /// Brings the ring key of our DID in `groupId` in line with the group
  /// (`docs/protocols/group-calls.md`, "Ring wake"; `GroupRingKeyPlan`): every recipient of a
  /// `gcall-start` is owed the key while the group is small enough to ring, and a DID that held it
  /// and is gone makes a new one. The key is the one of the DID this device speaks as: on a linked
  /// device its own, and none where it has none yet.
  ///
  /// - Parameter among: the groups this pass reconciles: the raise of the key's number, where one
  ///   is due, goes to one of them at most.
  /// - Returns: whether the key changed, so our DID is to be advertised again.
  public func reconcileGroupRingKey(groupId: String, among: [String] = []) async throws -> Bool {
    guard let store = ringKeys.withLock({ $0 }) else { return false }
    return try await transaction { [self] in
      guard let entity = try await conversationStore.getConversationById(groupId),
        KotlinText.equals(entity.type, ConversationType.group.rawValue),
        let party = try await partyOf(ConversationMapper.toDomainModel(entity))
      else { return false }
      guard let ours = try await devices.speakingDid(party.ourDid) else { return false }
      let linked = !KotlinText.equals(ours, party.ourDid)
      let now = clock.currentTimeMillis
      // A member may have filed a linked device's key under us, and keeps the higher `n`
      var raise = false
      if !linked, try await isRaised(groupId) {
        // The other groups are looked at only when this one could take a raise
        var others: [String] = []
        if try await store.isRaiseDue(
          groupId: groupId, now: now, next: GroupCallLimits.ringKeyRaiseMs,
          gap: GroupCallLimits.ringKeyRaiseGapMs)
        {
          for other in among where !KotlinText.equals(other, groupId) {
            if try await isRaised(other) { others.append(other) }
          }
        }
        raise = try await store.takeRaise(
          groupId: groupId, among: others, now: now, first: GroupCallLimits.ringKeyFirstRaiseMs,
          next: GroupCallLimits.ringKeyRaiseMs, gap: GroupCallLimits.ringKeyRaiseGapMs, draw: draw)
      }
      let rows = try await store.rows(groupId: groupId)
      let own = rows.first { KotlinText.equals($0.did, ours) }
      var sent: [String: Int64?] = [:]
      for row in rows where !KotlinText.equals(row.did, ours) {
        // A linked device keeps, negated, when it owes the member the same key again: one too old
        // to read its frame may have been updated since. Anything else it holds is owed now
        sent[row.did] =
          linked ? row.sentN.map { $0 < 0 && now < -$0 ? own?.n ?? 0 : 0 } : row.sentN
      }
      let plan = GroupRingKeyPlan.of(
        own: own.flatMap { row in row.n.map { (key: row.key, n: $0) } },
        sent: sent, recipients: party.recipients,
        members: try await groupMemberStore.getMemberCount(groupId: groupId), now: now,
        raise: raise, newKey: GroupRingKeyBody.newKey)
      if plan.renewed {
        try await store.renew(groupId: groupId, did: ours, key: plan.key, n: plan.n)
      } else if plan.n != own?.n {
        try await store.renumber(groupId: groupId, did: ours, n: plan.n)
      }
      try await store.delete(groupId: groupId, dids: plan.delete)
      for recipient in plan.queue {
        try await queue(.gcallRingKey, conversationId: groupId, recipient: recipient, now: now)
        let mark =
          linked ? -(max(now, plan.n) + draw(GroupCallLimits.ringKeyAgainMs)) : plan.n
        try await store.markSent(groupId: groupId, did: recipient, n: mark)
      }
      return plan.renewed
    }
  }

  /// Whether the `n` of our key in `groupId` is raised from time to time: a group that rings, under
  /// a root a linked device was listed under.
  private func isRaised(_ groupId: String) async throws -> Bool {
    guard let entity = try await conversationStore.getConversationById(groupId),
      KotlinText.equals(entity.type, ConversationType.group.rawValue),
      let party = try await partyOf(ConversationMapper.toDomainModel(entity)),
      try await groupMemberStore.getMemberCount(groupId: groupId) <= GroupCallLimits.ringMaxMembers
    else { return false }
    return try await devices.hadDevices(party.ourDid)
  }

  /// Sets where the ring keys of our group DIDs are read when their frames are built.
  public func setGroupRingKeys(_ store: GroupRingKeyStore) {
    ringKeys.withLock { $0 = store }
  }

  public func flushGroupCalls() async {
    _ = try? await flush()
  }

  public func setAvatar(_ jpeg: Data?) async throws -> Bool {
    // Runs to the end whatever happens to the caller, as `setDisplayName` does
    let outcome = try await Task { [self] () async throws -> (ok: Bool, changed: Bool) in
      let outcome = try await transaction { [self] () async throws -> (ok: Bool, changed: Bool) in
        let held = try await accountStore.avatarJpeg()
        if jpeg == nil && held == nil { return (true, false) }
        if let jpeg, jpeg == held { return (true, false) }
        guard let rev = nextProfileRev(try await accountStore.get()?.avatarRev ?? 0) else {
          return (false, false)
        }
        try await accountStore.setAvatarJpeg(jpeg, rev: rev)

        let now = clock.currentTimeMillis
        for entity in try await conversationStore.getConversationsByType(
          ConversationType.direct.rawValue)
        where !entity.blocked && entity.shareAvatar {
          guard let party = try await partyOf(ConversationMapper.toDomainModel(entity)) else {
            continue
          }
          for recipient in party.recipients {
            try await queue(
              .profileAvatar, conversationId: entity.id, recipient: recipient, now: now)
          }
        }
        return (true, true)
      }
      // Queued for our devices before the caller flushes what the contacts are owed, which may
      // wait, and in this task, which the screen's end does not cancel
      if outcome.changed {
        await syncRecorder.withLock { $0 }?.pictureChanged(conversationId: nil)
      }
      return outcome
    }.value
    return outcome.ok
  }

  /// Writes the picture another device of ours set, nil for none, under `rev` or the newer one
  /// held, and owes no contact a frame.
  public func takeAvatar(_ jpeg: Data?, rev: Int64) async throws {
    try await transaction { [self] in
      let held = Revisions.held(
        try await accountStore.get()?.avatarRev ?? 0, now: clock.currentTimeMillis)
      try await accountStore.setAvatarJpeg(jpeg, rev: max(held, rev))
    }
  }

  public func setShareAvatar(conversationId: String, share: Bool) async throws -> Bool {
    // Runs to the end whatever happens to the caller, as `setDisplayName` does
    let shared = try await Task { [self] () async throws -> Bool in
      try await writeShareAvatar(conversationId: conversationId, share: share)
    }.value
    if shared { acted(in: conversationId) }
    return shared
  }

  private func writeShareAvatar(conversationId: String, share: Bool) async throws -> Bool {
    let shared = try await transaction { [self] () async throws -> Bool in
      guard let entity = try await conversationStore.getConversationById(conversationId),
        KotlinText.equals(entity.type, ConversationType.direct.rawValue)
      else { return false }
      if entity.shareAvatar == share { return true }
      try await conversationStore.setShareAvatar(conversationId: conversationId, share: share)
      // With no picture there is nothing to show or to hide
      guard try await accountStore.avatarJpeg() != nil else { return true }
      // The contact holds the picture under the old revision, so the change goes out under a new one
      guard let rev = nextProfileRev(try await accountStore.get()?.avatarRev ?? 0) else {
        return false
      }
      try await accountStore.setAvatarRev(rev)
      // A blocked chat is owed it when it is unblocked
      guard !entity.blocked, let party = try await partyOf(ConversationMapper.toDomainModel(entity))
      else { return true }
      let now = clock.currentTimeMillis
      for recipient in party.recipients {
        try await queue(
          .profileAvatar, conversationId: conversationId, recipient: recipient, now: now)
      }
      return true
    }
    // Queued for our devices before the caller flushes what the contact is owed, which may wait
    if shared && !share {
      await syncRecorder.withLock { $0 }?.conversationChanged(
        conversationId, sharingStopped: true, unread: nil)
    }
    return shared
  }

  public func setGroupAvatar(groupId: String, jpeg: Data?) async throws -> Bool {
    try await Task { [self] () async throws -> Bool in
      let queued: [CodeUnitKey]? = try await transaction { [self] in
        guard let entity = try await conversationStore.getConversationById(groupId),
          KotlinText.equals(entity.type, ConversationType.group.rawValue),
          let party = try await partyOf(ConversationMapper.toDomainModel(entity)),
          try await weCreated(groupId)
        else { return nil }
        let held = try await conversationStore.avatarJpeg(conversationId: groupId)
        if jpeg == nil && held == nil { return nil }
        if let jpeg, jpeg == held { return nil }
        guard let rev = nextProfileRev(entity.avatarRev) else { return nil }

        let now = clock.currentTimeMillis
        try await conversationStore.setAvatar(conversationId: groupId, jpeg: jpeg, rev: rev)
        try await messageStore.insertNewMessage(
          MessageControlOps.systemLine(
            conversationId: groupId,
            content: SystemLineCodec.groupPictureContent(byDid: party.ourDid), at: now))
        var keys: [CodeUnitKey] = []
        for recipient in party.recipients {
          keys.append(
            try await queue(.groupAvatar, conversationId: groupId, recipient: recipient, now: now))
        }
        return keys
      }
      guard let queued else { return false }
      oweAtOnce(queued)
      acted(in: groupId)
      return true
    }.value
  }

  /// Whether our own row in `groupId` records its own group DID as the creator's.
  private func weCreated(_ groupId: String) async throws -> Bool {
    guard let member = try await groupMemberStore.getSelfMember(groupId: groupId),
      let admin = member.adminDid
    else { return false }
    return KotlinText.equals(admin, member.groupDid)
  }

  /// A frame went to `peerDid` and was ACKed, so its phone is awake: the quiet rows it is owed go
  /// in a pass of their own, and, from a chat with an isolated mailbox, every row it is owed, since
  /// this is one of the triggers such a chat has. The ACK of a quiet frame lands here too, and that
  /// pass finds nothing left for it.
  public func frameWent(to peerDid: String) {
    Task { [self] in _ = try? await releaseBehind(peerDid) }
  }

  func releaseBehind(_ recipient: String) async throws -> ControlFlushSummary {
    release(recipient)
    return try await runPasses()
  }

  func release(_ recipient: String) {
    state.withLock {
      $0.releases += 1
      $0.released[recipient] = $0.releases
    }
  }

  /// Marks quiet rows, queued and committed, as owed at once: any pass sends them.
  private func oweAtOnce(_ keys: [CodeUnitKey]) {
    state.withLock { $0.immediate.formUnion(keys) }
  }

  public func flush() async throws -> ControlFlushSummary {
    // A request that finds a pass running is not lost: the pass works from the rows it read at its
    // start, so the request is left in `requested` and the pass that holds the run goes again
    state.withLock { $0.requested = true }
    return try await runPasses()
  }

  public func flush(actedIn key: String) async throws -> ControlFlushSummary {
    acted(in: key)
    return try await flush()
  }

  /// Notes that the person did something in the chat `key`, so the next pass may send what it
  /// owes, bringing its mailbox up.
  private func acted(in key: String) {
    state.withLock {
      $0.releases += 1
      $0.acted[key] = $0.releases
    }
  }

  private func actedOnMessage(_ messageId: String) async throws {
    guard let message = try await messageStore.getMessageById(messageId) else { return }
    acted(in: message.conversationId)
  }

  public func flush(from ourDid: String, authenticatedAt: Int64) async throws
    -> ControlFlushSummary
  {
    state.withLock {
      $0.mailboxes[ourDid] = max(authenticatedAt, $0.mailboxes[ourDid] ?? authenticatedAt)
    }
    let summary = try await runPasses()
    await syncRecorder.withLock { $0 }?.flush(mailbox: ourDid, authenticatedAt: authenticatedAt)
    return summary
  }

  public func flush(sessionOf pair: RatchetPair) async throws -> ControlFlushSummary {
    state.withLock { _ = $0.sessions.insert(pair) }
    let summary = try await runPasses()
    await syncRecorder.withLock { $0 }?.sessionReady(ourDid: pair.ourDid, peerDid: pair.peerDid)
    return summary
  }

  /// The pass at connect: what is owed to the other devices of the account goes after the peers'
  /// frames. A pass that an inbound frame or a session starts sends none of it.
  public func flushAtConnect() async throws -> ControlFlushSummary {
    let summary = try await flush()
    await syncRecorder.withLock { $0 }?.flush()
    return summary
  }

  /// Tells the other devices of the account what this outbox sends for the person
  /// (`SyncRecording`).
  public func setSyncRecorder(_ recorder: any SyncRecording) {
    syncRecorder.withLock { $0 = recorder }
  }

  /// Sets what rings a member once its start went, and ends the ring with the call
  /// (`docs/protocols/group-calls.md`, "Ring wake").
  public func setGroupStartRings(_ rings: GroupStartRings) {
    groupStartRings.withLock { $0 = rings }
  }

  /// `frame` of a row of `kind` in `conversationId` went and the mediator took it.
  private func recordSent(kind: String, conversationId: String, frame: Frame) async {
    guard Self.syncedKinds.contains(kind), let recorder = syncRecorder.withLock({ $0 }),
      let inner = SyncInner.of(envelope: frame.envelope, createdTime: clock.currentTimeMillis)?
        .serialized(),
      isNews(kind: kind, conversationId: conversationId, frame: frame)
    else { return }
    await recorder.sent(conversationId: conversationId, inner: inner)
  }

  /// False for a name or picture of the group our other devices were told of already, behind another
  /// member's frame.
  private func isNews(kind: String, conversationId: String, frame: Frame) -> Bool {
    guard let rev = frame.rev else { return true }
    return state.withLock {
      $0.told.updateValue(rev, forKey: CodeUnitKey("\(kind)|\(conversationId)")) != rev
    }
  }

  /// Runs passes while a request or a release waits. A pass that is only a release sends nothing
  /// but the quiet rows of the recipients released.
  private func runPasses() async throws -> ControlFlushSummary {
    var sent = 0
    var dropped = 0
    var owed = 0
    while true {
      let claimed = state.withLock { state -> Claim? in
        // Nothing asked, or somebody else is running the pass and will see the request
        if !state.isAsked || state.running { return nil }
        let claim = Claim(
          full: state.requested, mailboxes: state.mailboxes, sessions: state.sessions,
          released: state.released, acted: state.acted)
        state.requested = false
        state.mailboxes = [:]
        state.sessions = []
        state.running = true
        return claim
      }
      guard let claimed else { break }
      let pass: ControlFlushSummary
      do {
        // What a pass may send is what was claimed for it, whoever happens to run it
        pass = try await MailboxReach.$current.withValue(nil) { try await runPass(claimed) }
      } catch {
        let waiting = state.withLock { state -> Bool in
          state.running = false
          return state.isAsked
        }
        // A request left while this pass ran has no runner now: a task of its own takes it
        if waiting { Task { [self] in _ = try? await runPasses() } }
        wakeIfIdle()
        throw error
      }
      state.withLock { $0.running = false }
      sent += pass.sent
      dropped += pass.dropped
      owed = pass.owed
    }
    wakeIfIdle()
    return ControlFlushSummary(sent: sent, dropped: dropped, owed: owed)
  }

  /// What one pass was asked for.
  private struct Claim: Sendable {
    let full: Bool
    let mailboxes: [String: Int64]
    let sessions: Set<RatchetPair>
    let released: [String: Int]
    let acted: [String: Int]
    /// The rows the pass is held to, nil for all of them.
    var only: Set<CodeUnitKey>?
  }

  /// Whether a row leaves in this pass, and whether its send may bring a link up.
  private enum Way: Comparable {
    case stays
    case intoLinkThatIsUp
    case dialling
  }

  /// The way of a row of a chat that speaks from the isolated mailbox `ourDid`.
  private func way(
    _ row: MessageControlOutboxRecord, from ourDid: String, in claim: Claim
  ) -> Way {
    if claim.acted[row.conversationId] != nil { return .dialling }
    if claim.released[row.recipientDid] != nil { return .intoLinkThatIsUp }
    if let at = claim.mailboxes[ourDid], row.queuedAt <= at { return .intoLinkThatIsUp }
    if claim.sessions.contains(RatchetPair(ourDid: ourDid, peerDid: row.recipientDid)) {
      return .intoLinkThatIsUp
    }
    return .stays
  }

  private func runPass(_ claim: Claim) async throws -> ControlFlushSummary {
    let (full, mailboxes, released) = (claim.full, claim.mailboxes, claim.released)
    let now = clock.currentTimeMillis
    defer {
      state.withLock { state in
        for (did, number) in released where state.released[did] == number {
          state.released[did] = nil
        }
        for (key, number) in claim.acted where state.acted[key] == number {
          state.acted[key] = nil
        }
      }
    }
    let queued = try await outboxStore.getAll().filter {
      claim.only?.contains(keyOf($0)) ?? true
    }
    // An edit before a reaction before a lifetime: what a person wrote matters more than what they
    // added to it
    let rows = Self.sendOrder.flatMap { kind in
      queued.filter { KotlinText.equals($0.kind, kind.rawValue) }
    }
    let deleteRows = queued.filter { KotlinText.equals($0.kind, ControlOutboxKind.delete.rawValue) }
    let chatDeleteRows = claim.only == nil ? try await chatDeletes.getAll() : []
    var tally = Tally(owed: rows.count + deleteRows.count + chatDeleteRows.count)
    var due = Set(queued.map(\.conversationId))
    // Our DID in each chat whose mailbox is isolated
    var own: [String: String] = [:]
    for id in due {
      if let did = try await isolated.isolatedDid(ofConversation: id) { own[id] = did }
    }
    if !full { due = try await conversations(due, speakingFrom: Set(mailboxes.keys)) }

    // A deleted chat's request first: nothing else for that chat is owed once it is gone
    for row in chatDeleteRows {
      var way: Way = full || mailboxes[row.ourDid] != nil ? .dialling : .stays
      if await isolated.isIsolated(row.ourDid) {
        if claim.acted[row.ourDid] != nil {
          way = .dialling
        } else if let at = mailboxes[row.ourDid], row.queuedAt <= at {
          way = .intoLinkThatIsUp
        } else if claim.sessions.contains(RatchetPair(ourDid: row.ourDid, peerDid: row.peerDid)) {
          way = .intoLinkThatIsUp
        } else {
          way = .stays
        }
      } else if tally.held {
        continue
      }
      if way == .stays || tally.down.contains(row.ourDid) { continue }
      try await flushChatDelete(row, dial: way == .dialling, now: now, tally: &tally)
    }

    // Deletes next: a message deleted for everyone should reach the peer before a lifetime change
    // does
    var deletes: [(key: CodeUnitKey, rows: [MessageControlOutboxRecord])] = []
    var dialled = Set<CodeUnitKey>()
    for row in deleteRows {
      let way: Way =
        if let did = own[row.conversationId] {
          self.way(row, from: did, in: claim)
        } else {
          due.contains(row.conversationId) ? .dialling : .stays
        }
      if way == .stays { continue }
      if way == .dialling { dialled.insert(CodeUnitKey(row.conversationId)) }
      let key = CodeUnitKey("\(row.conversationId)|\(row.recipientDid)")
      if let index = deletes.firstIndex(where: { $0.key == key }) {
        deletes[index].rows.append(row)
      } else {
        deletes.append((key, [row]))
      }
    }
    for group in deletes {
      let conversationId = group.rows[0].conversationId
      let did = own[conversationId]
      if did.map(tally.down.contains) ?? tally.held { continue }
      try await flushDeletes(
        group.rows, isolatedDid: did,
        dial: dialled.contains(CodeUnitKey(conversationId)), now: now, tally: &tally)
    }
    do {
      for row in rows {
        let did = own[row.conversationId]
        // A link that is down holds back its own chat only; the main socket, the chats on it
        if did.map(tally.down.contains) ?? tally.held { continue }
        let way: Way =
          if let did {
            self.way(row, from: did, in: claim)
          } else {
            due.contains(row.conversationId) ? .dialling : .stays
          }
        let isDue = way != .stays
        if Self.quietKinds.contains(row.kind) {
          // A pass held to some rows was asked for them
          let atOnce =
            isDue
            && (claim.only != nil || state.withLock { $0.immediate.contains(keyOf(row)) }
              || row.removal == RemovalTelling.atOnce || endsFreshStart(row, now))
          if released[row.recipientDid] == nil, !atOnce {
            // Held until a frame follows; one that has become moot is not held for ever
            if isDue, try await frameFor(row) == nil {
              tally.dropped += try await drop(row)
              tally.owed -= 1
            }
            continue
          }
        } else if !isDue {
          continue
        }
        try await flushRow(
          row, isolatedDid: did, dial: way == .dialling, now: now, tally: &tally)
      }
    }
    return finish(sent: tally.sent, dropped: tally.dropped, owed: tally.owed)
  }

  /// What one pass has done so far; `held` ends it for the chats on the main socket, and `down`
  /// holds the isolated mailboxes whose link took nothing.
  private struct Tally {
    var owed: Int
    var sent = 0
    var dropped = 0
    var held = false
    var down = Set<String>()
    /// The recipients nobody pays for: asked once in a pass, and their other rows wait without a
    /// frame.
    var unpaid = Set<String>()
  }

  /// Sends the `chat-delete` of `row`, from the DID it holds, to the peer and to each linked device
  /// of the peer's root as the device table stands now: no conversation is read, none is left. The
  /// row stays until every one of them has taken the frame, or refused it; a device that took it
  /// is not sent it again (`chatDeletesDelivered`, which a restart forgets, and a repeat is
  /// harmless).
  private func flushChatDelete(
    _ row: ChatDeleteOutboxRecord, dial: Bool, now: Int64, tally: inout Tally
  ) async throws {
    let targets = try await devices.fanOut([row.peerDid]).map(\.did)
    let keys = targets.map { CodeUnitKey("CHAT_DELETE|\(row.ourDid)|\($0)") }
    if now - row.queuedAt > Self.maxAgeMs {
      state.withLock { state in
        for key in keys {
          state.attempts[key] = nil
          state.chatDeletesDelivered.remove(key)
        }
      }
      tally.dropped += try await chatDeletes.remove(ourDid: row.ourDid, peerDid: row.peerDid)
      tally.owed -= 1
      return
    }
    var waiting = false
    var acked = 0
    for (did, key) in zip(targets, keys) {
      if state.withLock({ $0.chatDeletesDelivered.contains(key) }) { continue }
      let spent = state.withLock { $0.attempts[key] ?? 0 }
      if spent >= Self.maxAttempts || tally.unpaid.contains(did) {
        waiting = true
        continue
      }
      state.withLock { $0.attempts[key] = spent + 1 }
      let frame = Frame(
        envelope: ChatDeleteCodec.frame(from: row.ourDid, to: did), from: row.ourDid)
      switch try await send(frame, to: did, key: key, spent: spent, dial: dial) {
      case .acked:
        state.withLock { state in
          state.attempts[key] = nil
          state.chatDeletesDelivered.insert(key)
        }
        acked += 1
        tally.sent += 1
      // A refusal does not change on repeating
      case .refused:
        state.withLock { state in
          state.attempts[key] = nil
          state.chatDeletesDelivered.insert(key)
        }
      // That send asked for a session reset, so the next pass may find one; the row's age limit
      // still ends it
      case .noSession:
        state.withLock { $0.attempts[key] = spent }
        waiting = true
      case .unconfirmed:
        waiting = true
      case .unpaid:
        state.withLock { $0.attempts[key] = spent }
        tally.unpaid.insert(did)
        waiting = true
      case .held:
        state.withLock { $0.attempts[key] = spent }
        if await isolated.isIsolated(row.ourDid) {
          tally.down.insert(row.ourDid)
        } else {
          tally.held = true
        }
        return
      }
    }
    if waiting { return }
    state.withLock { state in
      for key in keys { state.chatDeletesDelivered.remove(key) }
    }
    let removed = try await chatDeletes.remove(ourDid: row.ourDid, peerDid: row.peerDid)
    tally.owed -= 1
    if acked == 0 { tally.dropped += removed }
  }

  /// Sends one `EDIT`, `REACTION`, `TIMER` or `CONFIRM` `row`.
  private func flushRow(
    _ row: MessageControlOutboxRecord, isolatedDid: String?, dial: Bool, now: Int64,
    tally: inout Tally
  ) async throws {
    if now - row.queuedAt > Self.maxAgeMs, !Self.quietKinds.contains(row.kind) {
      tally.dropped += try await drop(row)
      tally.owed -= 1
      return
    }
    let key = keyOf(row)
    let spent = state.withLock { $0.attempts[key] ?? 0 }
    if spent >= Self.maxAttempts || tally.unpaid.contains(row.recipientDid) { return }

    guard let frame = try await frameFor(row) else {
      tally.dropped += try await drop(row)
      tally.owed -= 1
      return
    }

    state.withLock { $0.attempts[key] = spent + 1 }
    let result = try await send(frame, to: row.recipientDid, key: key, spent: spent, dial: dial)
    switch result {
    case .acked:
      state.withLock { $0.attempts[key] = nil }
      await recordSent(kind: row.kind, conversationId: row.conversationId, frame: frame)
      if row.kind == ControlOutboxKind.gcallStart.rawValue {
        let taken = clock.currentTimeMillis
        state.withLock {
          $0.startsTaken = $0.startsTaken.filter { taken - $0.value < GroupCallLimits.endAtOnceMs }
          $0.startsTaken[startKey(row)] = taken
        }
        groupStartRings.withLock { $0 }?.started(
          row.conversationId, row.targetWireId, frame.from, row.recipientDid, row.queuedAt)
      }
      // A change queued while the frame was in flight moved queued_at on: the row stays owed
      if try await remove(row) > 0 { tally.owed -= 1 }
      tally.sent += 1
    case .refused:
      state.withLock { $0.attempts[key] = nil }
      // Else the member counts as sent and is never owed the key again
      if row.kind == ControlOutboxKind.gcallRingKey.rawValue {
        try await ringKeys.withLock({ $0 })?.markUnsent(
          groupId: row.conversationId, did: row.recipientDid)
      }
      tally.dropped += try await drop(row)
      tally.owed -= 1
    case .noSession:
      state.withLock { $0.attempts[key] = spent }
    case .unconfirmed:
      break
    case .unpaid:
      state.withLock { $0.attempts[key] = spent }
      tally.unpaid.insert(row.recipientDid)
    case .held:
      state.withLock { $0.attempts[key] = spent }
      if let isolatedDid { tally.down.insert(isolatedDid) } else { tally.held = true }
    }
  }

  /// Sends the `DELETE` rows `owedRows` that one recipient is owed in one chat, at most
  /// `MessageDeleteBody.maxIds` ids to a frame, built from the rows as they are now: the ids a row
  /// names are the only thing a frame holds, so a row has nothing to go stale.
  ///
  /// A row goes when the mediator ACKed its frame and its `queued_at` is what this pass read; one
  /// for a recipient that is no longer owed it (a member who left, a chat that is closed, a row for
  /// an id we no longer send as) or older than `maxAgeMs` is dropped. The attempts a recipient gets
  /// per process are counted for the recipient, not for a frame, since a frame is rebuilt from the
  /// rows that are left.
  private func flushDeletes(
    _ owedRows: [MessageControlOutboxRecord], isolatedDid: String?, dial: Bool, now: Int64,
    tally: inout Tally
  ) async throws {
    let conversationId = owedRows[0].conversationId
    let recipient = owedRows[0].recipientDid
    let key = keyOf(kind: ControlOutboxKind.delete.rawValue, conversationId, recipient)
    var fresh: [MessageControlOutboxRecord] = []
    for row in owedRows {
      if now - row.queuedAt > Self.maxAgeMs {
        tally.dropped += try await drop(row, key: key)
        tally.owed -= 1
      } else {
        fresh.append(row)
      }
    }
    if fresh.isEmpty || tally.unpaid.contains(recipient) { return }
    if state.withLock({ $0.attempts[key] ?? 0 }) >= Self.maxAttempts { return }

    var party: Party?
    if let entity = try await conversationStore.getConversationById(conversationId) {
      party = try await partyOf(ConversationMapper.toDomainModel(entity))
    }
    var sendable: [MessageControlOutboxRecord] = []
    if let party, party.recipients.contains(where: { KotlinText.equals($0, recipient) }) {
      sendable = fresh.filter { KotlinText.equals($0.targetSenderDid, party.ourDid) }
    }
    for row in fresh where !sendable.contains(row) {
      tally.dropped += try await drop(row, key: key)
      tally.owed -= 1
    }
    guard let party, !sendable.isEmpty else { return }

    // Oldest first, so a message is told about in the order it was deleted in
    sendable.sort { $0.queuedAt < $1.queuedAt }
    var rest = sendable[...]
    for body in MessageDeleteBody.chunks(of: sendable.map(\.targetWireId)) {
      let chunk = Array(rest.prefix(body.ids.count))
      rest = rest.dropFirst(chunk.count)
      let spent = state.withLock { $0.attempts[key] ?? 0 }
      if spent >= Self.maxAttempts { return }
      state.withLock { $0.attempts[key] = spent + 1 }
      let frame = Frame(
        envelope: body.frameOf(from: party.ourDid, to: recipient), from: party.ourDid)
      switch try await send(frame, to: recipient, key: key, spent: spent, dial: dial) {
      case .acked:
        state.withLock { $0.attempts[key] = nil }
        await recordSent(
          kind: ControlOutboxKind.delete.rawValue, conversationId: conversationId, frame: frame)
        for row in chunk {
          if try await remove(row) > 0 { tally.owed -= 1 }
        }
        tally.sent += 1
      case .refused:
        state.withLock { $0.attempts[key] = nil }
        for row in chunk { tally.dropped += try await drop(row, key: key) }
        tally.owed -= chunk.count
      case .noSession:
        state.withLock { $0.attempts[key] = spent }
        return
      case .unconfirmed:
        return
      case .unpaid:
        state.withLock { $0.attempts[key] = spent }
        tally.unpaid.insert(recipient)
        return
      case .held:
        state.withLock { $0.attempts[key] = spent }
        if let isolatedDid { tally.down.insert(isolatedDid) } else { tally.held = true }
        return
      }
    }
  }

  /// Sends `frame` to `to`; a send that never ended (a cancellation) spends nothing of the budget
  /// under `key`, which stood at `spent`.
  private func send(_ frame: Frame, to: String, key: CodeUnitKey, spent: Int, dial: Bool)
    async throws -> WireResult
  {
    do {
      // Set either way: a pass that a send started inherits what that send set
      return try await NoMailboxDial.$active.withValue(!dial) {
        try await wire.send(envelope: frame.envelope, from: frame.from, to: to)
      }
    } catch {
      state.withLock { $0.attempts[key] = spent }
      throw error
    }
  }

  private func finish(sent: Int, dropped: Int, owed: Int) -> ControlFlushSummary {
    if dropped > 0 || sent > 0 {
      log.debug("Control outbox pass: sent=\(sent) dropped=\(dropped) owed=\(owed)")
    }
    return ControlFlushSummary(sent: sent, dropped: dropped, owed: max(owed, 0))
  }

  private struct Frame {
    var envelope: String
    var from: String
    /// The revision of a `group-info`, which every member gets in a frame of their own.
    var rev: Int64?
  }

  /// The frame `row` owes now, from the chat's stored timer, our reaction row or the message as it
  /// is; nil when the row has become moot.
  private func frameFor(_ row: MessageControlOutboxRecord) async throws -> Frame? {
    guard let entity = try await conversationStore.getConversationById(row.conversationId) else {
      return nil
    }
    let conversation = ConversationMapper.toDomainModel(entity)
    guard let party = try await partyOf(conversation) else { return nil }
    if !party.recipients.contains(where: { KotlinText.equals($0, row.recipientDid) }) {
      return nil
    }
    switch row.kind {
    case ControlOutboxKind.reaction.rawValue:
      return try await reactionFrameFor(row, conversation, party)
    case ControlOutboxKind.pin.rawValue: return try await pinFrameFor(row, conversation, party)
    case ControlOutboxKind.edit.rawValue: return try await editFrameFor(row, conversation, party)
    case ControlOutboxKind.confirm.rawValue:
      guard conversation.type == .direct,
        let proof = row.payload.flatMap({
          Base64Url.decode($0, length: ContactFingerprint.proofBytes)
        })
      else { return nil }
      return Frame(
        envelope: ContactConfirmBody.frameOf(
          proof: Array(proof), from: party.ourDid, to: row.recipientDid),
        from: party.ourDid)
    case ControlOutboxKind.merge.rawValue:
      guard conversation.type == .direct,
        let body = row.payload.flatMap({ try? JSONObject(parsing: $0) }),
        let merge = ContactMergeBody.decode(.object(body))
      else { return nil }
      return Frame(
        envelope: ContactMergeBody.frameOf(merge, from: party.ourDid, to: row.recipientDid),
        from: party.ourDid)
    case ControlOutboxKind.delete.rawValue:
      // Built by `flushDeletes`, which lists every message the recipient is owed in one frame
      return nil
    case ControlOutboxKind.timer.rawValue:
      // A chat whose lifetime was never set has nothing to tell
      if conversation.disappearRev <= 0 { return nil }
      let timer = ChatTimer(secs: conversation.disappearSecs, rev: conversation.disappearRev)
      return Frame(
        envelope: ChatTimerCodec.frameOf(timer, from: party.ourDid, to: row.recipientDid),
        from: party.ourDid)
    case ControlOutboxKind.profileName.rawValue:
      return try await profileFrameFor(row, conversation, party)
    case ControlOutboxKind.groupName.rawValue:
      return try await groupInfoFrameFor(row, conversation, party)
    case ControlOutboxKind.profileAvatar.rawValue:
      return try await profileAvatarFrameFor(row, conversation, party)
    case ControlOutboxKind.groupAvatar.rawValue:
      return try await groupAvatarFrameFor(row, conversation, party)
    case ControlOutboxKind.gcallStart.rawValue:
      return groupCallStartFrameFor(row, conversation, party)
    case ControlOutboxKind.gcallEnd.rawValue:
      return groupCallEndFrameFor(row, conversation, party)
    case ControlOutboxKind.gcallRingKey.rawValue:
      return try await groupRingKeyFrameFor(row, conversation, party)
    case ControlOutboxKind.devices.rawValue:
      guard let body = row.payload.flatMap({ try? JSONValue.parseStrict($0) }),
        let devices = DevicesBody.decode(body)
      else { return nil }
      return Frame(
        envelope: DevicesBody.frameOf(devices, from: party.ourDid, to: row.recipientDid),
        from: party.ourDid)
    case ControlOutboxKind.spare.rawValue:
      guard let body = row.payload.flatMap({ try? JSONValue.parseStrict($0) }),
        let spare = SpareBundle.decode(body: body)
      else { return nil }
      return Frame(
        envelope: SpareBundle.frameOf(spare, from: party.ourDid, to: row.recipientDid),
        from: party.ourDid)
    default: return nil
    }
  }

  /// The `gcall-start` `row` owes: its body as it was queued; nil when the group is gone, the
  /// body does not read, the room's 12 hours have run out or the call is none of `startedCalls`.
  private func groupCallStartFrameFor(
    _ row: MessageControlOutboxRecord, _ conversation: Conversation, _ party: Party
  ) -> Frame? {
    guard conversation.type == .group,
      clock.currentTimeMillis - row.queuedAt <= Self.groupCallMaxAgeMs,
      let body = row.payload.flatMap({ try? JSONObject(parsing: $0) }),
      let start = GroupCallStartBody.decode(.object(body)),
      KotlinText.equals(start.groupId, conversation.id),
      state.withLock({ $0.startedCalls.contains(start.callId) })
    else { return nil }
    return Frame(
      envelope: GroupCallStartBody.frameOf(start, from: party.ourDid, to: row.recipientDid),
      from: party.ourDid)
  }

  /// The `gcall-end` `row` owes; nil when the group is gone or the call is older than its room.
  private func groupCallEndFrameFor(
    _ row: MessageControlOutboxRecord, _ conversation: Conversation, _ party: Party
  ) -> Frame? {
    guard conversation.type == .group,
      clock.currentTimeMillis - row.queuedAt <= Self.groupCallMaxAgeMs
    else { return nil }
    let end = GroupCallEndBody(groupId: conversation.id, callId: row.targetWireId)
    return Frame(
      envelope: GroupCallEndBody.frameOf(end, from: party.ourDid, to: row.recipientDid),
      from: party.ourDid)
  }

  /// The `gcall-ring-key` `row` owes, with our key in the group as it is now; nil when we hold none.
  private func groupRingKeyFrameFor(
    _ row: MessageControlOutboxRecord, _ conversation: Conversation, _ party: Party
  ) async throws -> Frame? {
    guard conversation.type == .group, let store = ringKeys.withLock({ $0 }) else { return nil }
    guard let ours = try await devices.speakingDid(party.ourDid),
      let own = try await store.rows(groupId: conversation.id).first(where: {
        KotlinText.equals($0.did, ours)
      }), let key = own.key, let n = own.n
    else { return nil }
    return Frame(
      envelope: GroupRingKeyBody.frameOf(
        GroupRingKeyBody(groupId: conversation.id, key: key, n: n), from: party.ourDid,
        to: row.recipientDid,
        type: KotlinText.equals(ours, party.ourDid) ? .gcallRingKey : .gcallRingKeyDevice),
      from: party.ourDid)
  }

  /// The `profile` `row` owes, from our account as it is now; nil when the chat is blocked or we
  /// have not renamed ourselves.
  private func profileFrameFor(
    _ row: MessageControlOutboxRecord, _ conversation: Conversation, _ party: Party
  ) async throws -> Frame? {
    if conversation.blocked { return nil }
    guard let account = try await accountStore.get(), account.nameRev > 0,
      let name = account.displayName
    else { return nil }
    return Frame(
      envelope: ProfileCodec.profileFrameOf(
        ProfileName(rev: account.nameRev, value: name), from: party.ourDid, to: row.recipientDid),
      from: party.ourDid)
  }

  /// The `group-info` `row` owes, from the group as it is now; nil unless we created it and its
  /// name was ever set.
  private func groupInfoFrameFor(
    _ row: MessageControlOutboxRecord, _ conversation: Conversation, _ party: Party
  ) async throws -> Frame? {
    guard conversation.type == .group, conversation.nameRev > 0, let name = conversation.name,
      try await weCreated(conversation.id)
    else { return nil }
    return Frame(
      envelope: ProfileCodec.groupInfoFrameOf(
        groupId: conversation.id, ProfileName(rev: conversation.nameRev, value: name),
        from: party.ourDid, to: row.recipientDid),
      from: party.ourDid, rev: conversation.nameRev)
  }

  /// The `profile` picture `row` owes, from our account as it is now: our picture, or its removal
  /// when we have none or hide it from this chat's peer. Nil when the chat is not a direct one or
  /// is blocked, or we never set a picture.
  /// The stored picture as bytes to send, nil when it is not one that may travel (a restored
  /// archive is not trusted), which is sent as the removal.
  private static func sendable(_ jpeg: Data?) -> [UInt8]? {
    jpeg.map { [UInt8]($0) }.flatMap { ProfileCodec.isAvatar($0) ? $0 : nil }
  }

  private func profileAvatarFrameFor(
    _ row: MessageControlOutboxRecord, _ conversation: Conversation, _ party: Party
  ) async throws -> Frame? {
    guard conversation.type == .direct, !conversation.blocked,
      let account = try await accountStore.get(), account.avatarRev > 0
    else { return nil }
    let jpeg = conversation.shareAvatar ? try await accountStore.avatarJpeg() : nil
    return Frame(
      envelope: ProfileCodec.profileFrameOf(
        avatar: ProfileAvatar(rev: account.avatarRev, jpeg: Self.sendable(jpeg)),
        from: party.ourDid, to: row.recipientDid),
      from: party.ourDid)
  }

  /// The `group-info` picture `row` owes, from the group as it is now; nil unless we created it
  /// and its picture was ever set.
  private func groupAvatarFrameFor(
    _ row: MessageControlOutboxRecord, _ conversation: Conversation, _ party: Party
  ) async throws -> Frame? {
    guard conversation.type == .group, conversation.avatarRev > 0,
      try await weCreated(conversation.id)
    else { return nil }
    let jpeg = try await conversationStore.avatarJpeg(conversationId: conversation.id)
    return Frame(
      envelope: ProfileCodec.groupInfoFrameOf(
        groupId: conversation.id,
        avatar: ProfileAvatar(rev: conversation.avatarRev, jpeg: Self.sendable(jpeg)),
        from: party.ourDid, to: row.recipientDid),
      from: party.ourDid, rev: conversation.avatarRev)
  }

  /// The `reaction` `row` owes, from our reaction row on its message as it is now: the emoji we
  /// hold, or a removal. Nil when the message is gone, was deleted, is in another chat, or we hold
  /// no row on it.
  private func reactionFrameFor(
    _ row: MessageControlOutboxRecord, _ conversation: Conversation, _ party: Party
  ) async throws -> Frame? {
    guard
      let target = try await messageStore.findBySenderAndWireId(
        senderDid: row.targetSenderDid, wireId: row.targetWireId),
      KotlinText.equals(target.conversationId, conversation.id),
      MessageControlOps.isTargetable(target),
      let reaction = try await messageStore.getReaction(
        messageId: target.id, reactorDid: party.ourDid)
    else { return nil }
    let body = ReactionBody(
      targetId: target.wireId, targetSender: target.wireSenderId, emoji: reaction.emoji,
      at: reaction.at)
    return Frame(envelope: body.frame(from: party.ourDid, to: row.recipientDid), from: party.ourDid)
  }

  /// The `pin` `row` owes, from the pin row on its message as it is now: when it ends, or an
  /// unpin. Nil when the message is gone, was deleted, is in another chat, or has no pin row.
  private func pinFrameFor(
    _ row: MessageControlOutboxRecord, _ conversation: Conversation, _ party: Party
  ) async throws -> Frame? {
    guard
      let target = try await messageStore.findBySenderAndWireId(
        senderDid: row.targetSenderDid, wireId: row.targetWireId),
      KotlinText.equals(target.conversationId, conversation.id),
      MessageControlOps.isTargetable(target),
      let pin = try await messageStore.getPin(messageId: target.id)
    else { return nil }
    let body = PinBody(
      targetId: target.wireId, targetSender: target.wireSenderId, until: pin.until, at: pin.at)
    return Frame(envelope: body.frame(from: party.ourDid, to: row.recipientDid), from: party.ourDid)
  }

  /// The `message-edit` `row` owes, from the message as it is now: its text, its preview and the
  /// counter of its last edit. Nil when the message is gone, deleted, view-once, in another chat, no
  /// longer ours under our DID in the chat, or was never edited.
  private func editFrameFor(
    _ row: MessageControlOutboxRecord, _ conversation: Conversation, _ party: Party
  ) async throws -> Frame? {
    guard
      let target = try await messageStore.findBySenderAndWireId(
        senderDid: row.targetSenderDid, wireId: row.targetWireId),
      KotlinText.equals(target.conversationId, conversation.id),
      MessageControlOps.isTargetable(target), !target.viewOnce,
      KotlinText.equals(target.wireSenderId, party.ourDid), let at = target.editedAt
    else { return nil }
    // The row keeps the preview without its picture, which is in its own table
    var preview = LinkPreviewCodec.decodeStored(target.linkPreview)
    if let stored = preview, stored.hasThumb,
      let thumb = try await messageStore.thumbOf(messageId: target.id)
    {
      preview = stored.withThumb([UInt8](thumb))
    }
    let body = MessageEditBody(
      id: target.wireId, at: at, text: target.content, linkPreview: preview,
      mentions: MentionsCodec.decode(stored: target.mentions, text: target.content))
    return Frame(envelope: body.frame(from: party.ourDid, to: row.recipientDid), from: party.ourDid)
  }

  /// Those of `ids` whose control frames leave from one of `mailboxes`.
  private func conversations(_ ids: Set<String>, speakingFrom mailboxes: Set<String>) async throws
    -> Set<String>
  {
    if mailboxes.isEmpty { return [] }
    var speaking: Set<String> = []
    for id in ids {
      guard let entity = try await conversationStore.getConversationById(id),
        let party = try await partyOf(ConversationMapper.toDomainModel(entity)),
        mailboxes.contains(party.ourDid)
      else { continue }
      speaking.insert(id)
    }
    return speaking
  }

  private struct Party {
    var ourDid: String
    var recipients: [String]
  }

  /// Who a chat's control frames go to, and as whom: each peer and each linked device of a peer, one
  /// frame apiece. Nil for a chat that carries none or has nobody on the wire.
  private func partyOf(_ conversation: Conversation) async throws -> Party? {
    if conversation.status != .active { return nil }
    switch conversation.type {
    case .direct:
      guard let ours = conversation.participants.first(where: \.isCurrentUser)?.userId else {
        return nil
      }
      let others = conversation.participants.filter { !$0.isCurrentUser }.map(\.userId)
        .filter { !KotlinText.equals($0, ours) }
      return Party(ourDid: ours, recipients: try await devices.fanOut(others).map(\.did))
    case .group:
      guard let ours = try await groupMemberStore.getOurGroupDid(groupId: conversation.id) else {
        return nil
      }
      let others = try await groupMemberStore.getOtherMemberDids(groupId: conversation.id)
        .filter { !KotlinText.equals($0, ours) }
      return Party(ourDid: ours, recipients: try await devices.fanOut(others).map(\.did))
    case .whistle, .noteToSelf:
      return nil
    }
  }

  /// Queues `recipient` for the `kind` row of `conversationId` and the message
  /// `targetSenderDid` sent as `targetWireId` (both empty for the chat's timer), strictly later
  /// than any row it replaces, so an ACK in flight cannot remove the new one. The row gets its send
  /// budget back.
  @discardableResult
  private func queue(
    _ kind: ControlOutboxKind, conversationId: String, targetSenderDid: String = "",
    targetWireId: String = "", recipient: String, now: Int64, payload: String? = nil,
    removal: Int = RemovalTelling.none
  ) async throws -> CodeUnitKey {
    let existing = try await outboxStore.queuedAt(
      kind: kind.rawValue, conversationId: conversationId, targetSenderDid: targetSenderDid,
      targetWireId: targetWireId, recipientDid: recipient)
    let at = existing.map { max(now, $0 + 1) } ?? now
    let row = MessageControlOutboxRecord(
      kind: kind.rawValue, conversationId: conversationId, targetSenderDid: targetSenderDid,
      targetWireId: targetWireId, recipientDid: recipient, queuedAt: at, payload: payload,
      removal: removal)
    try await outboxStore.enqueue(row)
    state.withLock { $0.attempts[keyOf(row)] = nil }
    return keyOf(row)
  }

  /// Removes `row` if it is as it was read. A row that is gone is no longer owed at once.
  private func remove(_ row: MessageControlOutboxRecord) async throws -> Int {
    let removed = try await outboxStore.removeIfUnchanged(
      kind: row.kind, conversationId: row.conversationId, targetSenderDid: row.targetSenderDid,
      targetWireId: row.targetWireId, recipientDid: row.recipientDid, queuedAt: row.queuedAt)
    if removed > 0 { state.withLock { _ = $0.immediate.remove(keyOf(row)) } }
    return removed
  }

  private func drop(_ row: MessageControlOutboxRecord, key: CodeUnitKey? = nil) async throws -> Int
  {
    state.withLock { $0.attempts[key ?? keyOf(row)] = nil }
    return try await remove(row)
  }

  /// Whether `row` ends a call whose start the queue of its recipient took a moment ago. It leaves
  /// by itself then, to stop the ring: the start has just woken that member, so the end brings no
  /// wake of its own.
  private func endsFreshStart(_ row: MessageControlOutboxRecord, _ now: Int64) -> Bool {
    guard row.kind == ControlOutboxKind.gcallEnd.rawValue,
      let taken = state.withLock({ $0.startsTaken[startKey(row)] })
    else { return false }
    return now - taken < GroupCallLimits.endAtOnceMs
  }

  private func startKey(_ row: MessageControlOutboxRecord) -> String {
    "\(row.targetWireId)|\(row.recipientDid)"
  }

  private func keyOf(_ row: MessageControlOutboxRecord) -> CodeUnitKey {
    CodeUnitKey(
      "\(row.kind)|\(row.conversationId)|\(row.targetSenderDid)|\(row.targetWireId)|\(row.recipientDid)"
    )
  }

  /// The attempts of the `kind` rows a recipient is owed in one chat, counted together.
  private func keyOf(kind: String, _ conversationId: String, _ recipient: String) -> CodeUnitKey {
    CodeUnitKey("\(kind)|\(conversationId)|\(recipient)")
  }
}
