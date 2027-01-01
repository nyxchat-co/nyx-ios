import Foundation
import NyxCallProtocol
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import os

/// What applying a `sync` item needs beyond the stores: the parts of the app that act on a chat or
/// the account. Each closure is the app's own way of doing what the item says.
public struct SyncEffects: Sendable {
  /// Advertises our DID in the chat again, as a mute or a block does.
  public var readvertise: @Sendable (_ conversationId: String) async throws -> Void
  /// Hands the handler document of a message a peer sent through the handlers of the socket, as if
  /// it had arrived here.
  public var inbound: @Sendable (_ document: String) async throws -> Void
  /// Sets the account's name here, and raises the level, without telling the peers or the other
  /// devices.
  public var applySettings: @Sendable (_ name: String?, _ level: PrivacyLevel?) async throws -> Void
  /// Takes a name that says when it was chosen (`rev`), with all of a rename made here but the
  /// frames to the contacts. False where the one held here is newer.
  public var takeName: @Sendable (_ name: String, _ rev: Int64) async throws -> Bool
  /// A picture another device sent, decoded and encoded again; nil when these bytes are refused.
  public var makeAvatar: @Sendable (_ jpeg: Data) async -> Data?
  /// Stores the account's picture another device set (`rev`), nil for none, and owes no contact a
  /// frame.
  public var takeAvatar: @Sendable (_ jpeg: Data?, _ rev: Int64) async throws -> Void
  /// Tells the other devices of the picture that is here (`nil` ours) once more.
  public var retellPicture: @Sendable (_ conversationId: String?) async -> Void
  /// Queues the level in force for the linked devices.
  public var tellLevel: @Sendable () async -> Void
  /// The level this linked device knows its main device at is another one now, by which its DIDs
  /// are advertised.
  public var mainLevelMoved: @Sendable () async -> Void
  /// The linked device `deviceId` wrote this main device an item that only an app which keeps
  /// ring tokens writes (`RingTokenSync.giveAgain`).
  public var heardRingKeeper: @Sendable (_ deviceId: String) async -> Void
  /// An item that linking owns, from the device `device` that may send it.
  public var linking: @Sendable (_ item: SyncItem, _ device: OwnDeviceRecord) async throws -> Void
  /// Deletes the direct chat the way a `chat-delete` of its peer does, without telling anyone.
  public var deleteChat: @Sendable (_ conversationId: String) async throws -> Void
  /// Leaves the group as the other device did, `erase` asking the members to delete what we wrote.
  public var leaveGroup:
    @Sendable (_ groupId: String, _ erase: Bool, _ heard: HeardAction) async throws -> Void
  /// Removes the member `memberDid` of a group we created, as the other device did.
  public var removeMember:
    @Sendable (_ groupId: String, _ memberDid: String, _ heard: HeardAction) async throws -> Void
  /// Adds the members the main device lists in the handler document `document`, its `group-members`.
  public var members: @Sendable (_ document: String) async throws -> Void
  /// Files the descriptor of an attachment message the other device sent, as ours and sent: its
  /// items wait to be downloaded. `body` is the descriptor and `bodyBytes` its size on the wire,
  /// `at` the time it was written and `sentAt` when it left that device, where the item says.
  public var storeAttachment:
    @Sendable (
      _ conversationId: String, _ ourDid: String, _ wireId: String, _ body: JSONObject,
      _ bodyBytes: Int, _ at: Int64, _ sentAt: Int64?
    ) async throws -> Void
  /// A chat was read on another device: the notification of unread messages goes when none is left.
  public var readElsewhere: @Sendable () async -> Void
  /// The id of the note to self of this device, which it makes when there is none.
  public var noteToSelf: @Sendable () async throws -> String
  /// Says, without a sound, that something of `kind` arrived late.
  public var quietNotice: @Sendable (NotificationKind) async -> Void
  /// Another device of ours turned down, or joined, a call of the chat: nothing rings for it here.
  public var callHandled:
    @Sendable (_ conversationId: String, _ word: CallHandledBody) async -> Void
  /// A group call another device of ours started, under our group DID `ourDid`: recorded as our
  /// own, and nothing rings for it.
  public var groupCallStarted:
    @Sendable (
      _ start: GroupCallStartBody, _ ourDid: String, _ conversationId: String, _ at: Int64
    ) async throws -> Void
  /// Queues `item`, which the linked device `deviceId` sent and this main device took, for the
  /// other linked devices (`SyncOutbox.passOn`).
  public var passOn: @Sendable (_ item: SyncItem, _ deviceId: String) async throws -> Void
  /// Passes that word of the linked device `deviceId` on to the other linked devices.
  public var passOnCallWord:
    @Sendable (
      _ inner: JSONObject, _ conversationId: String, _ ourDid: String, _ deviceId: String
    ) async -> Void

  public init(
    readvertise: @escaping @Sendable (String) async throws -> Void,
    inbound: @escaping @Sendable (String) async throws -> Void,
    applySettings: @escaping @Sendable (String?, PrivacyLevel?) async throws -> Void,
    tellLevel: @escaping @Sendable () async -> Void,
    mainLevelMoved: @escaping @Sendable () async -> Void,
    linking: @escaping @Sendable (SyncItem, OwnDeviceRecord) async throws -> Void = { _, _ in },
    deleteChat: @escaping @Sendable (String) async throws -> Void = { _ in },
    leaveGroup: @escaping @Sendable (String, Bool, HeardAction) async throws -> Void = {
      _, _, _ in
    },
    removeMember: @escaping @Sendable (String, String, HeardAction) async throws -> Void = {
      _, _, _ in
    },
    members: @escaping @Sendable (String) async throws -> Void = { _ in },
    storeAttachment:
      @escaping @Sendable (String, String, String, JSONObject, Int, Int64, Int64?) async throws
      -> Void = { _, _, _, _, _, _, _ in },
    readElsewhere: @escaping @Sendable () async -> Void = {},
    noteToSelf: @escaping @Sendable () async throws -> String = { throw CancellationError() },
    quietNotice: @escaping @Sendable (NotificationKind) async -> Void,
    callHandled: @escaping @Sendable (String, CallHandledBody) async -> Void = { _, _ in },
    passOnCallWord: @escaping @Sendable (JSONObject, String, String, String) async -> Void = {
      _, _, _, _ in
    },
    passOn: @escaping @Sendable (SyncItem, String) async throws -> Void = { _, _ in },
    takeName: @escaping @Sendable (String, Int64) async throws -> Bool = { _, _ in false },
    makeAvatar: @escaping @Sendable (Data) async -> Data? = { _ in nil },
    takeAvatar: @escaping @Sendable (Data?, Int64) async throws -> Void = { _, _ in },
    retellPicture: @escaping @Sendable (String?) async -> Void = { _ in },
    groupCallStarted:
      @escaping @Sendable (GroupCallStartBody, String, String, Int64) async throws -> Void = {
        _, _, _, _ in
      },
    heardRingKeeper: @escaping @Sendable (String) async -> Void = { _ in }
  ) {
    self.heardRingKeeper = heardRingKeeper
    self.groupCallStarted = groupCallStarted
    self.retellPicture = retellPicture
    self.makeAvatar = makeAvatar
    self.takeAvatar = takeAvatar
    self.takeName = takeName
    self.passOn = passOn
    self.callHandled = callHandled
    self.passOnCallWord = passOnCallWord
    self.readvertise = readvertise
    self.inbound = inbound
    self.applySettings = applySettings
    self.tellLevel = tellLevel
    self.mainLevelMoved = mainLevelMoved
    self.linking = linking
    self.deleteChat = deleteChat
    self.leaveGroup = leaveGroup
    self.removeMember = removeMember
    self.members = members
    self.storeAttachment = storeAttachment
    self.readElsewhere = readElsewhere
    self.noteToSelf = noteToSelf
    self.quietNotice = quietNotice
  }
}

/// Applies the `sync` frames of the account's other devices (navia's `docs/protocol.md`, 7.7):
/// nyx-android's `SyncApplier`.
///
/// ## Who may send what
/// A frame is read only when it arrives on a link pair of an own device (`own_devices`). Of its
/// items, the receiver keeps those that kind of sender may send (`SyncKind.sender`) and drops the
/// rest: only the main device sends `recv`, `lists`, `snapshot`, `tokens`, `ring`, `answer`,
/// `unlink` and `account-delete`; only a linked device sends `device-keys` and `ask`, and only to
/// the main device. A removal of a group member by a linked device counts only while that device is
/// in the list signed for our DID in the group, as the members check it. A leave counts from any
/// device still linked: one linked a moment ago is not in that list yet, and its leave would be
/// lost. A member list decides who may write in a group, so it is taken from the main device only.
/// An item of `settings` never lowers the privacy level. A frame of a main device whose identity key
/// changed is dropped whole until the person confirms it.
///
/// ## What an item changes
/// - `sent` is a message or control frame the other device wrote, applied as the sender, in the
///   chat: no unread, no notification, no receipt.
/// - `recv` is a message of a peer that a stale sender did not fan out to this device; it goes
///   through the handlers as if it had arrived, and they dedupe it on (root, id).
/// - `read` marks the chat read up to `until`; a lifetime that starts at read starts there.
/// - `picture` is our own picture or the one chosen for a contact, made anew here and under a `rev`
///   of its own; the contacts are owed nothing.
/// - `conv` and `settings` carry the state with a `rev`; the highest `rev` seen wins, and one that
///   is not higher changes nothing, nor does one `SyncStore.maxRevAhead` past this device's clock.
/// - `local-delete` removes the messages here only.
/// - what linking owns goes to `SyncEffects.linking`.
///
/// Everything a frame changes runs with `SyncOutbox.applyingRemote` set, so the change is not told
/// back to the device that made it. The linked devices have no pair with each other, so the main one
/// passes on to the other linked ones what one of them did and it took (`SyncEffects.passOn`); a
/// removal, a leave and a word about a call have paths of their own.
public final class SyncApplier: SyncFramesRepository {
  private let store: SyncStore
  private let devices: DeviceStore
  private let conversations: ConversationStore
  private let messages: MessageStore
  private let contacts: ContactStore
  private let groupMembers: GroupMemberStore
  private let transaction: any DatabaseTransactionRunner
  private let control: any MessageControlRepository
  private let deletion: any MessageDeletionRepository
  private let effects: SyncEffects
  private let relay: StaleListRelay
  private let routes: any SyncRoutes
  private let clock: any NyxClock
  private let log = NyxLog(.chat)
  /// When each chat was last told of late messages.
  private let told = OSAllocatedUnfairLock(initialState: [String: Int64]())
  /// The newest late message of a sender that the handlers kept for a roster: its chat is told of
  /// once a roster files it.
  private let kept = OSAllocatedUnfairLock(
    initialState: [String: (conv: String, wireId: String)]())

  public init(
    store: SyncStore, devices: DeviceStore, conversations: ConversationStore,
    messages: MessageStore, contacts: ContactStore, groupMembers: GroupMemberStore,
    transaction: any DatabaseTransactionRunner, control: any MessageControlRepository,
    deletion: any MessageDeletionRepository, effects: SyncEffects, relay: StaleListRelay,
    routes: any SyncRoutes = LinkPairSyncRoutes(), clock: any NyxClock = SystemClock()
  ) {
    self.routes = routes
    self.store = store
    self.devices = devices
    self.conversations = conversations
    self.messages = messages
    self.contacts = contacts
    self.groupMembers = groupMembers
    self.transaction = transaction
    self.control = control
    self.deletion = deletion
    self.effects = effects
    self.relay = relay
    self.clock = clock
  }

  /// Whether an item of `kind` from a device that is the main one, or is not, is read by a device
  /// that is the main one, or is not.
  static func allows(_ kind: SyncKind, senderIsMain: Bool, receiverIsMain: Bool) -> Bool {
    switch kind.sender {
    case .any: true
    case .main: senderIsMain
    case .linked: !senderIsMain && receiverIsMain
    }
  }

  public func checkStaleList(messageJson: String, newCall: Bool) async throws {
    try await relay.check(messageJson: messageJson, newCall: newCall)
  }

  public func applySync(messageJson: String) async throws {
    guard let frame = Frame(messageJson) else {
      log.debug("Unreadable sync frame dropped")
      return
    }
    let own = try await devices.ownDevices()
    let receiverIsMain = !own.contains { $0.main }
    guard
      let sender = own.first(where: { $0.linkPeerDid == frame.from && $0.linkOurDid == frame.to })
    else {
      guard let conversation = try await routes.conversation(from: frame.from, to: frame.to) else {
        log.debug("A sync frame from a DID that is no device of ours dropped")
        return
      }
      // On a mailbox pair the sender is the main device when we are not: the same stop applies
      if let main = own.first(where: { $0.main }),
        try await devices.isMainReplaced(ownDeviceId: main.id)
      {
        log.warning("A sync frame of a replaced main device dropped")
        return
      }
      // On a mailbox pair `via` names the device of ours whose DID the frame came from
      var linked: String?
      if receiverIsMain, let via = frame.via {
        linked = try await devices.device(via)?.ownerDeviceId
      }
      try await applyInConversation(
        conversation, body: frame.body, receiverIsMain: receiverIsMain, linked: linked)
      return
    }
    // The main device behind this pair has a new identity key and the person has not confirmed it
    // yet: nothing of it is taken, `unlink` and `account-delete` included (navia's
    // `docs/protocol.md`, 7.6)
    if sender.main, try await devices.isMainReplaced(ownDeviceId: sender.id) {
      log.warning("A sync frame of a replaced main device dropped")
      return
    }
    try await SyncOutbox.$applyingRemote.withValue(true) {
      var late: Set<String> = []
      // A level that could not be taken holds up nothing else: the frame fails once the rest is in
      var untaken: (any Error)?
      var keepsRings = false
      for item in SyncBody.decode(frame.body) {
        guard
          Self.allows(item.kind, senderIsMain: sender.main, receiverIsMain: receiverIsMain)
        else {
          log.warning(
            "A sync item that this device may not send was dropped: \(item.kind.rawValue)")
          continue
        }
        if !sender.main, Self.isOfRingKeeper(item) { keepsRings = true }
        do {
          if let chat = try await apply(item, from: sender) { late.insert(chat) }
        } catch  where item.kind == .settings {
          untaken = error
        }
      }
      if keepsRings { await effects.heardRingKeeper(sender.id) }
      try await tellOfLate(late)
      if let untaken { throw untaken }
    }
  }

  /// A frame between our two devices on the mailboxes of `conversation` (Maximum). It carries items
  /// of that chat only: a linking item or a setting, and an item of any other chat, is dropped, so
  /// a chat's mailbox never does what the link pair does. Only a device in the list of this chat's
  /// root resolves to `conversation`, so a group removal needs no check of its own here.
  private func applyInConversation(
    _ conversation: String, body: JSONValue?, receiverIsMain: Bool, linked: String?
  ) async throws {
    try await SyncOutbox.$applyingRemote.withValue(true) {
      var late: Set<String> = []
      var keepsRings = false
      for item in SyncBody.decode(body) {
        let ofChat: Bool
        switch item.kind {
        case .sent, .recv, .read, .conv, .localDelete, .picture:
          ofChat = item.conversationId == conversation
        default: ofChat = false
        }
        guard ofChat,
          Self.allows(item.kind, senderIsMain: !receiverIsMain, receiverIsMain: receiverIsMain)
        else {
          log.debug("A sync item that does not belong on this chat's mailboxes was dropped")
          continue
        }
        if receiverIsMain, Self.isRoster(item) {
          log.warning("A member list of a linked device was dropped")
          continue
        }
        if Self.isOfRingKeeper(item) { keepsRings = true }
        if let chat = try await applyItem(item, linked: linked) { late.insert(chat) }
      }
      if keepsRings, let linked { await effects.heardRingKeeper(linked) }
      try await tellOfLate(late)
    }
  }

  /// A `read` that names the messages and a `sent` that says when: members that came with the
  /// keeping of ring tokens.
  private static func isOfRingKeeper(_ item: SyncItem) -> Bool {
    switch item {
    case .read(_, _, let ids): ids != nil
    case .sent(_, _, let sentAt): sentAt != nil
    default: false
    }
  }

  private func apply(_ item: SyncItem, from sender: OwnDeviceRecord) async throws
    -> String?
  {
    if case .linking = item {
      try await effects.linking(item, sender)
      return nil
    }
    if case .sent(let conv, let inner, _) = item, !sender.main,
      inner.optString("type") == DIDCommType.groupRemove.rawValue,
      try await !devices.isListed(sender.id, inGroup: conv)
    {
      log.warning("A group removal of a device that is not listed in the group was dropped")
      return nil
    }
    if !sender.main, Self.isRoster(item) {
      log.warning("A member list of a linked device was dropped")
      return nil
    }
    if case .sent(let conv, let inner, _) = item,
      inner.optString("type") == DIDCommType.gcallHandled.rawValue
    {
      try await takeCallWord(inner, conv: conv, from: sender)
      return nil
    }
    if case .settings(let state) = item {
      try await takeSettings(state, from: sender)
      return nil
    }
    return try await applyItem(item, linked: sender.main ? nil : sender.id)
  }

  /// A `settings` item of the device `sender`. The main device's level is taken as it comes, a
  /// lowered one too, and ordered by what that device told before: a change made here must not hide
  /// it. A linked device's level is answered with the one in force.
  private func takeSettings(_ state: SyncSettingsState, from sender: OwnDeviceRecord) async throws {
    // A name whose revision is far past our clock would outrank every later rename, here and at
    // the contacts
    let name = state.name.flatMap { name in
      Revisions.isSound(state.nameRev ?? 0, now: clock.currentTimeMillis) ? name : nil
    }
    // One that says when it was chosen is ordered by that alone, whatever the rest is ordered by
    if let name, let nameRev = state.nameRev, !name.allSatisfy(\.isWhitespace),
      try await effects.takeName(name, nameRev), !sender.main
    {
      try await effects.passOn(nameAlone(name, nameRev: nameRev, rev: state.rev), sender.id)
    }
    // A device of 1.0 names no rev for a name: it goes by the item's
    let unrevised = state.nameRev == nil ? name : nil
    if sender.main {
      // Whatever the revision: it is a fact about the main device's version, not a setting
      if state.holdsUnmoved { try await devices.noteMainHoldsUnmoved() }
      try await followMain(state)
      try await applySettings(SyncSettingsState(rev: state.rev, name: unrevised, level: nil))
      return
    }
    do {
      try await applySettings(
        SyncSettingsState(rev: state.rev, name: unrevised, level: state.level),
        passingNameFrom: sender.id)
    } catch {
      try await keepUntaken(state)
      throw error
    }
    // Applied or not: the linked device does not know what became of its raise, and the other
    // linked ones did not hear of it. Only a main device answers
    if state.level != nil, try await !devices.ownDevices().contains(where: \.main) {
      await effects.tellLevel()
    }
  }

  /// A `settings` item that carries the name and nothing else: the level a linked device hears is
  /// the main one's, which tells it itself. Its revision is not past our clock: a linked device's
  /// could otherwise outrank what this main device says next.
  private func nameAlone(_ name: String, nameRev: Int64? = nil, rev: Int64) -> SyncItem {
    .settings(
      SyncSettingsState(
        rev: min(rev, clock.currentTimeMillis), name: name, nameRev: nameRev))
  }

  /// A linked device's raise that this main device could not take, which its session's start tries
  /// again: the frame runs a bounded number of times, and one that was taken but not stored is in
  /// force by its next run, so nothing else would.
  private func keepUntaken(_ state: SyncSettingsState) async throws {
    guard let level = state.level.flatMap(PrivacyLevel.init(deviceName:)),
      let index = PrivacyLevel.allCases.firstIndex(of: level)
    else { return }
    try await devices.noteUntakenLevel(index)
  }

  private func followMain(_ state: SyncSettingsState) async throws {
    let known = try await devices.mainLevel()
    guard let level = state.level.flatMap(PrivacyLevel.init(deviceName:)),
      let index = PrivacyLevel.allCases.firstIndex(of: level),
      try await devices.noteMainLevel(index, rev: state.rev, now: clock.currentTimeMillis)
    else { return }
    // Ahead of the takeover: one that fails leaves the level noted, and finds no change next time
    if try await devices.mainLevel() != known { await effects.mainLevelMoved() }
    // Not only when it is higher than ours: the takeover compares under its own lock, where a
    // lowering under way cannot slip past it
    try await effects.applySettings(nil, level)
  }

  private static func isRoster(_ item: SyncItem) -> Bool {
    guard case .sent(_, let inner, _) = item else { return false }
    return inner.optString("type") == DIDCommType.groupMembers.rawValue
  }

  /// `linked` is the linked device that sent the item, on a main device: what it did is passed on
  /// to the other linked ones, unless it was refused. Returns the chat a late message came to.
  private func applyItem(_ item: SyncItem, linked: String?) async throws -> String? {
    let taken: Bool
    switch item {
    case .sent(let conv, let inner, let sentAt):
      // Queued before the chat goes: a lock or a kill between the two would lose it, as the frame
      // that runs again finds no chat
      if let linked, try await isChatDelete(conv: conv, inner: inner) {
        try await effects.passOn(item, linked)
        _ = try await applySent(conv: conv, inner: inner, sentAt: sentAt)
        return nil
      }
      taken = try await applySent(conv: conv, inner: inner, sentAt: sentAt)
    case .recv(let conv, let from, let receivedAt, let inner):
      return try await applyRecv(
        conv: conv, from: from, receivedAt: receivedAt, inner: inner)
    case .read(let conv, let until, let ids):
      taken = try await applyRead(conv: conv, until: until, ids: ids)
    case .conv(let state):
      try await applyConv(state, linked: linked)
      return nil
    case .localDelete(let conv, let ids):
      taken = try await applyLocalDelete(conv: conv, wireIds: ids)
    case .settings(let state):
      try await applySettings(state)
      return nil
    case .picture(let conv, let rev, let jpeg):
      try await applyPicture(conv: conv, rev: rev, jpeg: jpeg, linked: linked)
      return nil
    case .linking:
      return nil
    }
    if let linked, taken { try await effects.passOn(item, linked) }
    return nil
  }

  private func isChatDelete(conv: String, inner: JSONObject) async throws -> Bool {
    guard inner.optString("type") == DIDCommType.chatDelete.rawValue else { return false }
    return try await conversations.getConversationById(conv)?.type
      == ConversationType.direct.rawValue
  }

  // MARK: - Messages

  /// The chat of this device that `conv`, as an item names it, is: its one note to self for the
  /// note's sync id.
  private func localChat(_ conv: String) async throws -> String {
    conv == Conversation.noteToSelfSyncId ? try await effects.noteToSelf() : conv
  }

  /// False when nothing of it was taken.
  private func applySent(conv named: String, inner: JSONObject, sentAt: Int64?) async throws -> Bool
  {
    let conv = try await localChat(named)
    guard let record = try await conversations.getConversationById(conv),
      let ourDid = try await ourDid(in: record), let id = inner.optNonEmptyString("id"),
      let type = inner.optNonEmptyString("type"), let text = SyncInner.text(of: inner)
    else {
      log.debug("A synced message of a chat this device does not hold dropped")
      return false
    }
    let created =
      inner.has("created_time") ? inner.optLong("created_time") : clock.currentTimeMillis
    let body = InboundMessageJson.bodyValue(text)
    let payload = SyncInner.document(inner, from: ourDid, to: [], receivedAt: created) ?? ""
    switch type {
    case DIDCommType.basicMessage.rawValue:
      try await storeSent(
        record, ourDid: ourDid, wireId: id, text: text, at: created, sentAt: sentAt)
    case DIDCommType.reaction.rawValue:
      guard let reaction = ReactionBody.decode(body) else { return false }
      _ = try await control.applyReaction(
        conversationId: conv, reactorDid: ourDid, body: reaction, payload: payload)
    case DIDCommType.pin.rawValue:
      guard let pin = PinBody.decode(body) else { return false }
      _ = try await control.applyPin(
        conversationId: conv, actorDid: ourDid, body: pin, payload: payload)
    case DIDCommType.messageEdit.rawValue:
      guard let edit = MessageEditBody.decode(body) else { return false }
      _ = try await control.applyEdit(
        conversationId: conv, authorDid: ourDid, body: edit, payload: payload)
    case DIDCommType.messageDelete.rawValue:
      guard let delete = MessageDeleteBody.decode(body) else { return false }
      _ = try await deletion.applyDelete(
        conversationId: conv, authorDid: ourDid, wireIds: delete.ids)
    case DIDCommType.chatTimer.rawValue:
      guard let timer = ChatTimerCodec.ofFrame(body) else { return false }
      _ = try await control.applyChatTimer(
        conversationId: conv, byDid: ourDid, timer: timer, receivedAt: created)
    case DIDCommType.attachment.rawValue:
      guard let body = try? JSONObject(parsing: text) else { return false }
      try await effects.storeAttachment(
        conv, ourDid, id, body, text.utf8.count, created, sentAt)
      try await messages.markFromSync(senderDid: ourDid, wireId: id)
    case DIDCommType.chatDelete.rawValue:
      guard record.type == ConversationType.direct.rawValue else { return false }
      try await effects.deleteChat(conv)
    case DIDCommType.groupLeave.rawValue:
      guard let leave = GroupLeaveBody.decode(body), leave.groupId == conv else { return false }
      try await effects.leaveGroup(leave.groupId, leave.erase, HeardAction(id: id, at: created))
    case DIDCommType.groupRemove.rawValue:
      guard let removal = GroupRemoveBody.decode(body), removal.groupId == conv else {
        return false
      }
      try await effects.removeMember(
        removal.groupId, removal.did, HeardAction(id: id, at: created))
    case DIDCommType.groupMembers.rawValue:
      guard body.objectValue?.optString("group_id") == conv else { return false }
      try await effects.members(payload)
    case DIDCommType.gcallStart.rawValue:
      guard let start = GroupCallStartBody.decode(body),
        KotlinText.equals(start.groupId, record.id)
      else { return false }
      try await effects.groupCallStarted(start, ourDid, record.id, created)
    case DIDCommType.groupInfo.rawValue:
      guard let info = ProfileCodec.parseGroupInfo(body), info.groupId == conv else {
        return false
      }
      if let name = info.name {
        _ = try await control.applyGroupName(
          groupId: conv, byDid: ourDid, name: name, receivedAt: created)
      }
      if let avatar = info.avatar {
        _ = try await control.applyGroupAvatar(
          groupId: conv, byDid: ourDid, avatar: avatar, receivedAt: created)
      }
    default:
      log.debug("A synced frame of a type this build does not apply dropped")
      return false
    }
    return true
  }

  /// The message another device of ours wrote, filed as ours and sent: the unread count, the
  /// notifier and the receipt queue are not touched. Its clock runs from `sentAt`, when it left
  /// that device (`MessageControlOps.expiryOfSent`); one whose time is over is not stored, and
  /// leaves what the sweep would.
  private func storeSent(
    _ record: ConversationRecord, ourDid: String, wireId: String, text: String, at time: Int64,
    sentAt: Int64?
  ) async throws {
    let isGroup = record.type == ConversationType.group.rawValue
    let split = ReplyToCodec.splitBody(text, isWhistle: false, isGroup: isGroup)
    var message = Message.createTextMessage(
      conversationId: record.id, senderId: ourDid, content: split.text, clock: clock)
    message.replyTo = split.replyTo
    message.linkPreview = split.linkPreview
    message.mentions = split.mentions
    message.ttlSecs = split.timer.flatMap { $0.secs > 0 ? $0.secs : nil }
    message.wireId = wireId
    message.timestamp = time
    message.status = .sent
    let thumb = message.linkPreview?.thumb.map {
      LinkPreviewThumbRecord(messageId: message.id, thumb: Data($0))
    }
    let stored = message
    let messages = messages
    let conversations = conversations
    let now = clock.currentTimeMillis
    try await transaction {
      if try await messages.findBySenderAndWireId(senderDid: ourDid, wireId: wireId) != nil {
        return
      }
      if try await messages.isTombstoned(senderDid: ourDid, wireId: wireId, now: now) { return }
      var withQuote = stored
      withQuote.replyTo = try await MessageControlOps.quoteAsStored(
        messageStore: messages, reply: stored.replyTo, now: now)
      var row = MessageMapper.toEntity(withQuote)
      row.fromSync = true
      row.expiresAt = MessageControlOps.expiryOfSent(
        in: ConversationType(rawValue: record.type), ttlSecs: row.ttlSecs, sentAt: sentAt,
        now: now)
      if let expiresAt = row.expiresAt, expiresAt <= now {
        try await MessageControlOps.removeRow(
          messageStore: messages, row: row, now: now, purgingCopies: false)
      } else {
        try await messages.insertNewMessage(row)
        if let thumb { try await messages.insertThumb(thumb) }
        try await MessageControlOps.applyParked(messageStore: messages, stored: row, now: now)
      }
      if let timer = split.timer {
        _ = try await MessageControlOps.adoptTimer(
          messageStore: messages, conversationStore: conversations, conversationId: record.id,
          timer: timer, byDid: nil, lineAt: stored.timestamp - 1)
      }
      try await conversations.updateTimestamp(
        conversationId: record.id, timestamp: stored.timestamp, now: now)
    }
  }

  /// How far behind this device's clock the time a relayed message is filed at may be before it is
  /// late. One written offline and sent hours later is late by this too.
  static let lateAfterMs: Int64 = 5 * 60 * 1_000

  /// How long a chat that was told of late messages is not told again.
  static let quietAgainMs: Int64 = 5 * 60 * 1_000

  /// The chat `conv` when the item brought it a message that is late and was not here yet.
  private func applyRecv(conv: String, from: String, receivedAt: Int64, inner: JSONObject)
    async throws -> String?
  {
    guard let type = inner.optNonEmptyString("type"), SyncInner.relayed.contains(type),
      let record = try await conversations.getConversationById(conv),
      let ourDid = try await ourDid(in: record),
      try await maySend(type, from: from, in: record),
      let id = inner.optNonEmptyString("id")
    else {
      log.debug("A relayed message that names no peer of the chat dropped")
      return nil
    }
    let late = receivedAt < clock.currentTimeMillis - Self.lateAfterMs
    // A group call that old is not one to ring for or to join
    if late && type == DIDCommType.gcallStart.rawValue { return nil }
    guard
      let document = SyncInner.document(
        inner, from: from, to: [ourDid], receivedAt: receivedAt, late: late)
    else { return nil }
    var news = false
    if late, type == DIDCommType.basicMessage.rawValue || type == DIDCommType.attachment.rawValue {
      news = try await messages.findBySenderAndWireId(senderDid: from, wireId: id) == nil
    }
    try await effects.inbound(document)
    guard news else { return nil }
    guard try await messages.findBySenderAndWireId(senderDid: from, wireId: id) != nil else {
      kept.withLock { $0[from] = (conv, id) }
      return nil
    }
    return conv
  }

  /// The chats in which a late message that was kept for a roster is filed by now.
  private func filedSinceKept() async throws -> Set<String> {
    var chats: Set<String> = []
    for (from, late) in kept.withLock({ $0 }) {
      if try await messages.findBySenderAndWireId(senderDid: from, wireId: late.wireId) != nil {
        kept.withLock { $0[from] = nil }
        chats.insert(late.conv)
      }
    }
    return chats
  }

  /// Says once, without a sound, that late messages are waiting, after the whole frame: what it
  /// says was read on another device is not told of, nor what a muted or hidden chat holds.
  private func tellOfLate(_ chats: Set<String>) async throws {
    var kinds: Set<NotificationKind> = []
    let released = try await filedSinceKept()
    for id in chats.union(released) {
      guard let record = try await conversations.getConversationById(id) else { continue }
      let chat = ConversationMapper.toDomainModel(record)
      if chat.unreadCount > 0 && !chat.isMuted && !chat.isHidden && isDueQuietNotice(id) {
        kinds.insert(.of(type: chat.type, isHidden: false))
      }
    }
    for kind in kinds { await effects.quietNotice(kind) }
  }

  /// Whether the chat `id` was not told of late messages just now, and notes that it is.
  private func isDueQuietNotice(_ id: String) -> Bool {
    let now = clock.currentTimeMillis
    return told.withLock { told in
      if let at = told[id], (0..<Self.quietAgainMs).contains(now - at) { return false }
      told[id] = now
      return true
    }
  }

  /// The erase of this phone: what the erased account was told of says nothing of the next one.
  public func forgetTold() {
    told.withLock { $0 = [:] }
    kept.withLock { $0 = [:] }
  }

  /// Whether a relayed `type` of `did` goes to the handlers of `record`: from a peer of the chat,
  /// or a group's message that they keep until a roster names its sender. The main device queues
  /// what it kept that way ahead of the roster that named the sender, so it is not known here yet.
  /// One with a member row, of one who left too, is no such newcomer.
  private func maySend(_ type: String, from did: String, in record: ConversationRecord)
    async throws -> Bool
  {
    if try await isPeer(did, in: record) { return true }
    guard record.type == ConversationType.group.rawValue,
      type == DIDCommType.basicMessage.rawValue || type == DIDCommType.attachment.rawValue,
      try await !groupMembers.hasRow(groupDid: did)
    else { return false }
    // The other side of a direct chat is no member to wait for: its message would be filed there
    return try await !conversations.findAnyConversationCandidates(did).contains { candidate in
      candidate.type == ConversationType.direct.rawValue
        && ConversationMapper.toDomainModel(candidate).participants
          .contains { !$0.isCurrentUser && $0.userId == did }
    }
  }

  /// Whether `did` is a member of `record` other than ourselves: the other participant of a direct
  /// chat, or a member of a group.
  private func isPeer(_ did: String, in record: ConversationRecord) async throws -> Bool {
    let conversation = ConversationMapper.toDomainModel(record)
    switch conversation.type {
    case .direct:
      return conversation.participants.contains { !$0.isCurrentUser && $0.userId == did }
    case .group:
      return try await groupMembers.findAllRowsByGroupDid(did)
        .contains { $0.groupId == record.id && !$0.isSelf && $0.leftAt == nil }
    default:
      return false
    }
  }

  /// The DID this device speaks as in `record`, or nil for a chat nothing is sent in.
  private func ourDid(in record: ConversationRecord) async throws -> String? {
    let conversation = ConversationMapper.toDomainModel(record)
    switch conversation.type {
    case .group: return try await groupMembers.getOurGroupDid(groupId: record.id)
    case .direct, .noteToSelf:
      return conversation.participants.first(where: \.isCurrentUser)?.userId
    default: return nil
    }
  }

  // MARK: - State

  /// How far from its time an app that does not name what it read may have its newest message
  /// stamped here: each device gets a frame of its own and moves the mediator's time onto its own
  /// clock.
  static let copySpreadMs: Int64 = 3_000

  private func applyRead(conv named: String, until: Int64, ids: [String]?) async throws -> Bool {
    let conv = try await localChat(named)
    guard let record = try await conversations.getConversationById(conv),
      let own = ConversationMapper.toDomainModel(record).participants.first(where: \.isCurrentUser)
    else { return false }
    try await conversations.setMarkedUnread(ids: [conv], marked: false)
    let read: [String]
    if let ids {
      read = try await receivedAs(ids, in: conv, own: own.userId)
    } else {
      let nearest = try await messages.nearestIncoming(
        conversationId: conv, currentUserId: own.userId, at: until, within: Self.copySpreadMs)
      read = nearest.map { [$0] } ?? []
    }
    _ = try await messages.markIncomingAsRead(
      conversationId: conv, currentUserId: own.userId, until: until, named: read)
    try await conversations.recountUnread(conversationId: conv, currentUserId: own.userId)
    await effects.readElsewhere()
    return true
  }

  /// The messages from others that `wireIds` name. An id two of them carry names none: a member
  /// of a group can reuse the id of another member's message.
  private func receivedAs(_ wireIds: [String], in conv: String, own: String) async throws
    -> [String]
  {
    var seen = Set<[UInt8]>()
    let distinct = wireIds.filter { seen.insert(Array($0.utf8)).inserted }
    var found: [[UInt8]: [String]] = [:]
    for start in stride(from: 0, to: distinct.count, by: SyncBody.maxIds) {
      let chunk = Array(distinct[start..<min(start + SyncBody.maxIds, distinct.count)])
      for row in try await messages.resolveWireIds(conversationId: conv, wireIds: chunk)
      where !KotlinText.equals(row.senderId, own) {
        found[Array(row.wireId.utf8), default: []].append(row.id)
      }
    }
    return found.values.compactMap { $0.count == 1 ? $0[0] : nil }
  }

  /// Takes our picture (`named` nil) or the one of a direct chat's contact, ordered apart from all
  /// else. What is passed on is the picture as it is stored here, not as it came, and the revision
  /// is kept after that: a run cut short does both again when its frame does.
  private func applyPicture(conv named: String?, rev: Int64, jpeg: Data?, linked: String?)
    async throws
  {
    if let named {
      guard
        try await conversations.getConversationById(named)?.type
          == ConversationType.direct.rawValue
      else { return }
    }
    let key = SyncOutbox.pictureKey(named)
    let now = clock.currentTimeMillis
    guard try await store.wouldRaiseRev(key, to: rev, now: now) else { return }
    let before = try await store.picture(of: named)?.jpeg
    var made: Data?
    if let jpeg {
      guard let anew = await effects.makeAvatar(jpeg) else { return }
      made = anew
    }
    // Decoding takes long, so what is held is read again where it is written: a picture saved or
    // removed here meanwhile is the newer one and stays. The picture itself is compared: its
    // revision also moves where only the sharing of it was switched
    let stored = try await transaction { [self, made] in
      guard try await store.wouldRaiseRev(key, to: rev, now: now),
        try await store.picture(of: named)?.jpeg == before
      else { return false }
      if let named {
        try await conversations.setContactPicture(conversationId: named, jpeg: made, now: now)
      } else {
        try await effects.takeAvatar(made, rev)
      }
      return true
    }
    if stored { try await passOn(.picture(conv: named, rev: rev, jpeg: made), from: linked) }
    // Held also where the picture here stayed. That one was numbered without knowing of this
    // revision, which its sender would keep it out by: told again, it goes out above
    let raised = try await store.raiseRev(key, to: rev, now: now)
    let taken = stored ? made : before
    if raised, try await store.picture(of: named)?.jpeg != taken {
      await effects.retellPicture(named)
    }
  }

  /// Queues `item` for the other linked devices, where a linked one sent what it tells of.
  private func passOn(_ item: SyncItem, from linked: String?) async throws {
    if let linked { try await effects.passOn(item, linked) }
  }

  /// The revision is kept after the effects and after the item is queued for the other linked
  /// devices, so a change that failed or was cut short is applied and passed on when its frame runs
  /// again: each write sets what the item says.
  private func applyConv(_ state: SyncConversationState, linked: String?) async throws {
    let conv = try await localChat(state.conv)
    // By the id the item names the chat with: this device numbers its own changes under that one
    let key = "conv:\(state.conv)"
    let now = clock.currentTimeMillis
    // One far past our clock is taken in no part, and goes no further
    guard Revisions.isSound(state.rev, now: now),
      let before = try await conversations.getConversationById(conv)
    else { return }
    // A picture switched off holds whatever came since: no sync switches it back on, so no other
    // change can have overtaken it
    guard try await store.wouldRaiseRev(key, to: state.rev, now: now) else {
      if try await stopSharing(before, as: state) {
        try await passOn(.conv(state), from: linked)
      }
      return
    }
    let mutedUntil: Int64? = state.muteUntil == 0 ? nil : state.muteUntil
    let ids = [conv]
    // What is advertised goes first, with the advertise right behind it: a run that finds it
    // already written does not know that it changed
    if before.mutedUntil != mutedUntil {
      try await conversations.setMuted(ids: ids, mutedUntil: mutedUntil)
    }
    if before.blocked != state.blocked {
      try await conversations.setBlocked(conversationId: conv, blocked: state.blocked)
    }
    let flipsAlways = (before.mutedUntil == .max) != (mutedUntil == .max)
    if flipsAlways || before.blocked != state.blocked {
      try await effects.readvertise(conv)
    }
    try await conversations.setArchived(ids: ids, archived: state.archived)
    try await conversations.setPinned(ids: ids, pinned: state.pinned && !state.archived)
    if try await contacts.getContactById(conv) != nil {
      try await contacts.setNickname(contactId: conv, nickname: state.nickname)
    }
    if let unread = state.unread, unread != before.markedUnread {
      try await conversations.setMarkedUnread(ids: ids, marked: unread)
    }
    _ = try await stopSharing(before, as: state)
    try await passOn(.conv(state), from: linked)
    _ = try await store.raiseRev(key, to: state.rev, now: now)
  }

  /// Switches our picture off for the contact of a direct chat, never on. The flag alone is
  /// written, so the contact is sent nothing from here. False when `state` asks for no such thing.
  private func stopSharing(_ chat: ConversationRecord, as state: SyncConversationState) async throws
    -> Bool
  {
    guard state.shareAvatar == false, chat.type == ConversationType.direct.rawValue else {
      return false
    }
    try await conversations.setShareAvatar(conversationId: chat.id, share: false)
    return true
  }

  /// True for a chat held here, whether or not a message named is: another device may hold it.
  private func applyLocalDelete(conv named: String, wireIds: [String]) async throws -> Bool {
    let conv = try await localChat(named)
    guard try await conversations.getConversationById(conv) != nil else { return false }
    let rows = try await messages.resolveWireIds(conversationId: conv, wireIds: wireIds)
    if !rows.isEmpty {
      _ = try await deletion.deleteForMe(conversationId: conv, messageIds: rows.map(\.id))
    }
    return true
  }

  /// The revision is kept after the effect, so one that failed is done when its frame runs again.
  /// `sender` is the linked device whose name, taken here, is passed on to the others before that.
  private func applySettings(_ state: SyncSettingsState, passingNameFrom sender: String? = nil)
    async throws
  {
    let now = clock.currentTimeMillis
    guard try await store.wouldRaiseRev("settings", to: state.rev, now: now) else { return }
    let level = state.level.flatMap(PrivacyLevel.init(deviceName:))
    let name = state.name.flatMap { $0.allSatisfy(\.isWhitespace) ? nil : $0 }
    if name != nil || level != nil {
      // A level that is not above ours changes nothing
      try await effects.applySettings(name, level)
      if let level { try await forgetTaken(level) }
    }
    if let name { try await passOn(nameAlone(name, rev: state.rev), from: sender) }
    _ = try await store.raiseRev("settings", to: state.rev, now: now)
  }

  /// A raise kept from a run that failed is in force and stored once a level as high has been
  /// taken over.
  private func forgetTaken(_ level: PrivacyLevel) async throws {
    guard let index = PrivacyLevel.allCases.firstIndex(of: level),
      let owed = try await devices.untakenLevel(), owed <= index
    else { return }
    try await devices.forgetUntakenLevel()
  }

  /// The parts of a handler document a `sync` frame is read by.
  private struct Frame {
    let from: String
    let to: String
    let via: String?
    let body: JSONValue?

    init?(_ messageJson: String) {
      guard let json = try? JSONObject(parsing: messageJson),
        let from = json.optNonEmptyString("from"),
        let to = json.optJSONArray("to")?.optNonEmptyString(0)
      else { return nil }
      self.from = from
      self.to = to
      via = json.optNonEmptyString(InboundMessageJson.fieldVia)
      body = json.opt("body")
    }
  }
}

// MARK: - Calls handled on another device

extension SyncApplier {
  /// A word of another device about a call of the chat `conv`. It is read here, on a link pair,
  /// and nowhere else: on a chat's mailboxes, or from a peer, the type is one nothing applies. The
  /// main device passes a linked device's word on to the other linked ones.
  private func takeCallWord(_ inner: JSONObject, conv: String, from sender: OwnDeviceRecord)
    async throws
  {
    guard let record = try await conversations.getConversationById(conv),
      let ourDid = try await ourDid(in: record), let text = SyncInner.text(of: inner),
      let word = CallHandledBody.decode(InboundMessageJson.bodyValue(text))
    else {
      log.debug("A word about a call of a chat this device does not hold dropped")
      return
    }
    // A group call is named with its group, a one-to-one call with its direct chat alone
    let isOfChat =
      if let group = word.groupId {
        record.type == ConversationType.group.rawValue && group.utf8.elementsEqual(conv.utf8)
      } else {
        record.type == ConversationType.direct.rawValue
      }
    guard isOfChat else {
      log.debug("A word about a call that does not fit its chat dropped")
      return
    }
    await effects.callHandled(conv, word)
    if !sender.main { await effects.passOnCallWord(inner, conv, ourDid, sender.id) }
  }
}
