import Foundation
import NyxDomain
import NyxFoundation
import NyxNetwork
import NyxPersistence
import NyxProtocol
import os

/// The queue of `sync` items owed to the other devices of the account, and what sends it
/// (navia's `docs/protocol.md`, 7.7): nyx-android's `SyncOutbox`.
///
/// The user's own actions call the `SyncRecording` methods, which write one row per other device
/// into `sync_outbox` and return; an account with one device has no other device, so nothing is
/// written. Rows leave over the link pair of each device, as a `sync` frame sealed in the pair's
/// ratchet session, when:
/// - a frame the person wrote went to a peer (`frameWent(to:)`), or
/// - the connection comes up (`flush()`).
/// Nothing else starts a send, so an item never leaves behind a frame the person did not write.
/// At Maximum a frame to a peer releases the items of that peer's chat only, so no two chats are
/// tied together in time; the items of linking are the exception, as the person links a device
/// on purpose (`queueFor`).
///
/// A row is removed when the mediator took the frame, or refused it for good. A frame that found no
/// session, or no connection, leaves its rows, and the next pass sends them. A `read`, `conv`,
/// `settings` or `picture` row replaces the older one of its chat, as only the last state matters.
public final class SyncOutbox: SyncRecording, PeerFrameFollower {
  /// What one frame's items add up to, as text, at most: a frame is sealed and padded, and the
  /// onion limit is 262,144 bytes.
  static let maxFrameBytes = 24 * 1024

  /// Kept with a row passed on from a linked device and never sent: it does not outlive its chat,
  /// its timer or thirty days.
  private static let relayed = "relayed"

  /// How many rows passed on from linked devices wait for one device; the oldest go first.
  static let maxRelayed = 2_000

  /// What the main device does not pass on as a linked device sent it: it has a path of its own, or
  /// none is allowed.
  private static let ownPaths: Set<String> = [
    DIDCommType.groupRemove.rawValue, DIDCommType.groupLeave.rawValue,
    DIDCommType.groupMembers.rawValue, DIDCommType.gcallHandled.rawValue,
  ]

  /// Set while the applier of a `sync` frame runs: a change it makes is what another device
  /// already told us, and is never told back.
  @TaskLocal static var applyingRemote = false

  /// How many ids of recorded `sent` messages are remembered, so a message that several recipients
  /// acknowledge is queued once.
  private static let rememberedIds = 512

  private let store: SyncStore
  private let devices: DeviceStore
  private let conversations: ConversationStore
  private let contacts: ContactStore
  private let wire: any ControlWire
  private let draw: @Sendable (ClosedRange<Int64>) -> Int64
  private let routes: any SyncRoutes
  private let clock: any NyxClock
  private let sleeper: any Clock<Duration>
  private let spread: @Sendable ([String]) -> Void
  private let log: NyxLog

  /// How long the items that wait for a frame wait below Maximum: one pass sends what came in meanwhile.
  static let flushDebounce: Duration = .seconds(2)

  /// How long a leave waits for the other devices to be told of it first.
  static let leaveWait: Duration = .seconds(5)

  private static let hour: Int64 = 60 * 60 * 1_000

  /// How long a report of this device's keys that names a mailbox waits after it is queued, in ms,
  /// and how long the next one on its link pair waits after it. Each is drawn: a wait known in
  /// advance would tell when the mailbox was made.
  static let reportDelay = 3 * hour...24 * hour
  static let reportGap = 6 * hour...18 * hour
  /// How long a report that could go waits for a link-up of the sweep before any link-up of its
  /// pair carries it.
  static let reportLate = 72 * hour...120 * hour

  /// The draws of a running app.
  public static let systemDraw: @Sendable (ClosedRange<Int64>) -> Int64 = { Int64.random(in: $0) }

  private static let passPoll: Duration = .milliseconds(20)

  /// What a pass may send. At the levels below Maximum everything goes on the one link pair, so
  /// the scope does not narrow it.
  enum Scope: Sendable, Hashable {
    /// The pass at connect: nothing that goes on an isolated mailbox (`IsolatedMailboxes`).
    case all
    /// Behind a frame of the chat.
    case conversation(String)
    /// The leave of a group, right before its mailbox closes.
    case leaving(String)
    /// The items of no chat, for something the person just did in linking or in the account.
    case linking
    /// As `linking`, for one device: at Maximum no other pair is written.
    case device(String)
    /// The items of no chat that nobody asked for just now: none on an isolated link pair.
    case unaskedLinking
    /// The items of no chat, for work a mailbox caused: on a link pair only where that pair is the
    /// mailbox or is no mailbox, and no link is brought up for them.
    case reached(String?)
    /// What was queued for one mailbox when its link authenticated. `reports` is true where the
    /// sweep dialled that link (`SweptLinkUp`); without it only a report that is late by days goes.
    case mailbox(String, authenticatedAt: Int64, reports: Bool)
    /// A frame arrived on the mailbox of a link pair: what the pair owes, but the DIDs a linked
    /// device made, which wait for the pair's own link-up.
    case heard(String)
  }

  /// When what is queued for the one device goes out.
  public enum Send: Sendable {
    /// Now, bringing the link pair up if need be: the person asked for it.
    case now
    /// As `now`, and at Maximum over the pair of this device alone.
    case alone
    /// Now below Maximum. On an isolated link pair only once its link is up: a send that answers a
    /// frame would time the two together.
    case unasked
    /// With the next pass: the caller is inside a transaction or a receive.
    case later
    /// As `later`, for what a move queued: at Maximum it leaves a mailbox pair only on a link-up
    /// the sweep dialled, or once it is days late. Anything sooner would be tied to the move.
    case swept
  }

  private struct State: Sendable {
    var running = false
    var requested: Set<Scope> = []
    var recorded: [String] = []
    var soon: Task<Void, Never>?
    /// The mailboxes of the chats being deleted, by chat and device, read while the chats stood.
    var gone: [String: [String: (our: String, peer: String)]] = [:]
    /// The snapshot being made, until it is queued.
    var snapshot: Snapshot?
  }

  /// The snapshot being made for one device, with the chats made meanwhile.
  private struct Snapshot: Sendable {
    let deviceId: String
    var made: [String] = []
    /// Once set, a chat made from here on needs an item of its own.
    var closed = false
  }

  private let state = OSAllocatedUnfairLock(initialState: State())
  /// One state at a time is read, numbered and queued, so what waits under the higher revision is
  /// never the older state.
  let numbering = AsyncLock()
  /// The gate of the words about calls (`sendingCallWords`).
  private let callWordGate = OSAllocatedUnfairLock<CallWordGate?>(initialState: nil)

  public init(
    store: SyncStore, devices: DeviceStore, conversations: ConversationStore,
    contacts: ContactStore, wire: any ControlWire,
    draw: @escaping @Sendable (ClosedRange<Int64>) -> Int64,
    routes: any SyncRoutes = LinkPairSyncRoutes(),
    clock: any NyxClock = SystemClock(), sleeper: any Clock<Duration> = ContinuousClock(),
    spread: @escaping @Sendable ([String]) -> Void = { _ in }
  ) {
    self.spread = spread
    self.sleeper = sleeper
    self.routes = routes
    self.store = store
    self.devices = devices
    self.conversations = conversations
    self.contacts = contacts
    self.wire = wire
    self.draw = draw
    self.clock = clock
    log = NyxLog(.chat)
  }

  // MARK: - SyncRecording

  public func sent(conversationId: String, inner: String, sentAt: Int64?) async {
    guard !Self.applyingRemote, let json = try? JSONObject(parsing: inner),
      let id = json.optNonEmptyString("id"), isFirstRecord(id)
    else { return }
    guard let record = try? await conversations.getConversationById(conversationId),
      record.type == ConversationType.direct.rawValue
        || record.type == ConversationType.group.rawValue
        || record.type == ConversationType.noteToSelf.rawValue
    else { return }
    let conv = syncId(of: record)
    await queue(
      .sent(conv: conv, inner: json, sentAt: sentAt), replacing: false,
      sends: .conversation(conv))
  }

  /// The chat as an item names it: the note to self goes by one id on every device.
  private func syncId(of record: ConversationRecord) -> String {
    record.type == ConversationType.noteToSelf.rawValue
      ? Conversation.noteToSelfSyncId : record.id
  }

  private func syncId(ofChat id: String) async -> String {
    (try? await conversations.getConversationById(id)).map(syncId) ?? id
  }

  public func read(conversationId: String, until: Int64, wireIds: [String]) async {
    guard !Self.applyingRemote else { return }
    let conv = await syncId(ofChat: conversationId)
    await queue(.read(conv: conv, until: until, newestOf: wireIds), replacing: true)
  }

  public func conversationChanged(_ conversationId: String) async {
    await conversationChanged(conversationId, sharingStopped: false, unread: nil)
  }

  public func conversationChanged(_ conversationId: String, sharingStopped: Bool, unread: Bool?)
    async
  {
    guard !Self.applyingRemote, !(await ownDevices()).isEmpty else { return }
    try? await numbering.withLock {
      guard let record = try? await conversations.getConversationById(conversationId) else {
        return
      }
      let nickname = try? await contacts.getContactById(conversationId)?.nickname
      let conv = syncId(of: record)
      let key = "conv:\(conv)"
      guard let rev = try? await store.nextRev(key, now: clock.currentTimeMillis) else { return }
      let state = SyncConversationState(
        conv: conv, rev: rev, muteUntil: record.mutedUntil ?? 0, pinned: record.isPinned,
        archived: record.isArchived, blocked: record.blocked, nickname: nickname,
        shareAvatar: sharingStopped ? false : nil, unread: unread)
      await queue(.conv(state), replacing: true)
    }
  }

  /// Where the revisions of a picture are counted: one place for ours, one for each chat.
  static func pictureKey(_ conversationId: String?) -> String {
    "picture:\(conversationId ?? "")"
  }

  public func pictureChanged(conversationId: String?) async {
    guard !Self.applyingRemote, !(await ownDevices()).isEmpty else { return }
    try? await numbering.withLock {
      guard let picture = try? await store.picture(of: conversationId) else { return }
      let key = Self.pictureKey(conversationId)
      let now = clock.currentTimeMillis
      guard let next = try? await store.nextRev(key, now: now) else { return }
      // Not under the picture's own revision, which the other devices hold as theirs
      let rev = max(next, Revisions.held(picture.rev, now: now))
      try? await store.putRev(key, rev)
      await queue(
        .picture(conv: conversationId, rev: rev, jpeg: picture.jpeg), replacing: true)
    }
  }

  /// `pictureChanged` for the applier, which keeps it from telling anything else: one another
  /// device sent was overtaken by the picture here.
  public func retellPicture(conversationId: String?) async {
    await Self.$applyingRemote.withValue(false) {
      await pictureChanged(conversationId: conversationId)
    }
  }

  public func localDelete(conversationId: String, wireIds: [String]) async {
    guard !Self.applyingRemote, !wireIds.isEmpty else { return }
    let conv = await syncId(ofChat: conversationId)
    for ids in stride(from: 0, to: wireIds.count, by: SyncBody.maxIds) {
      let chunk = Array(wireIds[ids..<min(ids + SyncBody.maxIds, wireIds.count)])
      await queue(.localDelete(conv: conv, ids: chunk), replacing: false)
    }
  }

  public func chatDeleting(conversationId: String) async {
    guard !Self.applyingRemote, await routes.perConversation() else { return }
    for device in await ownDevices() {
      guard let pair = try? await routes.pair(of: device, conversationId: conversationId) else {
        continue
      }
      state.withLock { $0.gone[conversationId, default: [:]][device.id] = pair }
    }
  }

  public func chatDeleted(conversationId: String) async {
    guard !Self.applyingRemote else { return }
    let inner = SyncInner.inner(
      id: WireLimits.newID(), type: DIDCommType.chatDelete.rawValue, body: "{}",
      createdTime: clock.currentTimeMillis)
    // Deleting the chat is the person's act in it: the mailboxes read for it may be brought up,
    // as nothing will name them for a later pass once the app is restarted
    let gone = state.withLock { $0.gone[conversationId] }
    do {
      try await queue(
        .sent(conv: conversationId, inner: inner), for: await ownDevices(), replacing: false,
        sends: gone == nil ? .conversation(conversationId) : .leaving(conversationId),
        keeping: gone ?? [:])
    } catch {
      log.warning("A sync item could not be queued: \(errorTypeName(error))")
    }
  }

  /// The `sync_revs` key prefix of a chat the other devices were told of.
  private static let toldPrefix = "contact:"
  /// The one of a chat they were told of while it waited for the other person.
  private static let waitingPrefix = "contact-waiting:"

  /// Keeps that `conversationId` was told to the other devices, so its end can be told too.
  func noteTold(_ conversationId: String, waiting: Bool) async {
    do {
      try await store.putRev(
        (waiting ? Self.waitingPrefix : Self.toldPrefix) + conversationId, 1)
    } catch {
      log.warning("A told chat was not marked: \(errorTypeName(error))")
    }
  }

  /// Told too where another device ended the chat: a second computer has it still, and the one
  /// that did drops nothing it does not hold.
  public func chatEnded(conversationId: String, moved: Bool) async {
    let own = await ownDevices()
    if own.isEmpty || own.contains(where: \.main) { return }
    do {
      let waited = try await store.rev(Self.waitingPrefix + conversationId) != nil
      let active = try await store.rev(Self.toldPrefix + conversationId) != nil
      let unsent = try await store.removeContactItems(conversationId: conversationId)
      try await store.removeRev(Self.waitingPrefix + conversationId)
      try await store.removeRev(Self.toldPrefix + conversationId)
      guard active ? !moved : waited || unsent else { return }
      let item = SyncItem.sent(
        conv: conversationId,
        inner: SyncInner.inner(
          id: WireLimits.newID(), type: DIDCommType.chatDelete.rawValue, body: "{}",
          createdTime: clock.currentTimeMillis))
      // A chat nobody answered has no mailbox to a device of ours, so what ends it goes the way
      // that told of it: the link pair, at that pair's turns
      for device in own where device.platform == ContactSync.computer {
        var json = item.encoded()
        json.put(Self.keptOurDid, device.linkOurDid)
        json.put(Self.keptPeerDid, device.linkPeerDid)
        guard let body = json.serialized() else { continue }
        try await store.enqueue(
          deviceId: device.id, kind: item.kind.rawValue, conversationId: conversationId,
          body: body, now: clock.currentTimeMillis, replacing: false)
      }
    } catch {
      log.warning("The other devices were not told of an ended chat: \(errorTypeName(error))")
    }
  }

  public func sendSoon() async {
    await flushSoon()
  }

  // MARK: - The snapshot of a new device

  /// The snapshot of `deviceId` is about to be read. The chats there are now are in it; one made
  /// from here on goes to that device behind the snapshot, which is filed only on a device that has
  /// no chat yet, and what is said in any chat goes behind both.
  func snapshotBegins(deviceId: String) {
    state.withLock { $0.snapshot = Snapshot(deviceId: deviceId) }
  }

  /// Whether `conversationId` needs no item for `device` now: the snapshot still to be made carries
  /// it, or it follows the one being made.
  func comesWithSnapshot(_ device: OwnDeviceRecord, conversationId: String) -> Bool {
    let kept: Bool? = state.withLock { state in
      guard var snapshot = state.snapshot, snapshot.deviceId == device.id else { return nil }
      if !snapshot.closed {
        snapshot.made.append(conversationId)
        state.snapshot = snapshot
      }
      return !snapshot.closed
    }
    return kept ?? Self.isUnanswered(device)
  }

  /// Whether the snapshot of `device` is not queued yet. What is said in a chat waits for it: the
  /// device drops an item of a chat it does not have.
  private func awaitsSnapshot(_ device: OwnDeviceRecord) -> Bool {
    state.withLock { $0.snapshot?.deviceId == device.id } || Self.isUnanswered(device)
  }

  /// A device has no name until it has answered the link, and its snapshot is made after that.
  private static func isUnanswered(_ device: OwnDeviceRecord) -> Bool {
    !device.main && device.name.isEmpty
  }

  /// Queues the snapshot `items` of `deviceId`, behind them the chats made while it was read, as
  /// `contact` reads them, and behind both what those chats and the others are owed; then sends.
  /// `onQueued` runs once all of it is queued. False when the snapshot could not be queued.
  func queueSnapshot(
    deviceId: String, items: [SyncItem],
    contact: @Sendable (String) async -> SyncItem?,
    onQueued: @Sendable () -> Void
  ) async -> Bool {
    defer { endSnapshot(deviceId: deviceId) }
    guard await queueFor(deviceId: deviceId, items: items, send: .later) else { return false }
    let made = state.withLock { state -> [String] in
      guard state.snapshot?.deviceId == deviceId else { return [] }
      state.snapshot?.closed = true
      return state.snapshot?.made ?? []
    }
    var contacts: [SyncItem] = []
    for conversationId in made {
      if let item = await contact(conversationId) { contacts.append(item) }
    }
    await queueFor(deviceId: deviceId, items: contacts, send: .later)
    do { try await store.moveChatItemsBehind(deviceId: deviceId) } catch {
      log.warning("What waits for a snapshot was not moved behind it: \(errorTypeName(error))")
    }
    endSnapshot(deviceId: deviceId)
    onQueued()
    await flush(.linking)
    return true
  }

  func endSnapshot(deviceId: String) {
    state.withLock { state in
      if state.snapshot?.deviceId == deviceId { state.snapshot = nil }
    }
  }

  public func memberRemoved(groupId: String, memberDid: String, heard: HeardAction?) async throws {
    try await queueAction(
      groupId: groupId, type: .groupRemove,
      body: GroupRemoveBody(groupId: groupId, did: memberDid).encoded(), heard: heard)
  }

  public func groupLeft(groupId: String, erase: Bool, heard: HeardAction?) async throws {
    // At Maximum the leave was queued before the group went. One that did not go stays with its
    // mailbox; one that was never given a mailbox has no way out
    if await routes.perConversation() {
      return try await dropLeaves(of: groupId, onlyUnrouted: true)
    }
    try await queueLeave(groupId: groupId, erase: erase, heard: heard)
  }

  public func leaving(groupId: String, erase: Bool, heard: HeardAction?, successor: String?) async {
    guard await routes.perConversation() else { return }
    do {
      // Read while the group stands: nothing names its mailboxes once it is left
      var kept: [String: (our: String, peer: String)] = [:]
      for device in await ownDevices() {
        if let pair = try? await routes.pair(of: device, conversationId: groupId) {
          kept[device.id] = pair
        }
      }
      // One queued by a leave that was cut off is replaced
      try await dropLeaves(of: groupId)
      try await queueLeave(
        groupId: groupId, erase: erase, heard: heard, successor: successor, keeping: kept)
      _ = try await withTimeoutOrNil(Self.leaveWait, clock: sleeper) { [self] in
        await flush(.leaving(groupId))
        // A pass that was running took the request over
        while state.withLock({ $0.running }) { try await Task.sleep(for: Self.passPoll) }
      }
    } catch {
      log.warning("The other devices were not told of a leave: \(errorTypeName(error))")
    }
  }

  private func queueLeave(
    groupId: String, erase: Bool, heard: HeardAction?, successor: String? = nil,
    keeping routes: [String: (our: String, peer: String)] = [:]
  ) async throws {
    try await queueAction(
      groupId: groupId, type: .groupLeave,
      body: GroupLeaveBody(groupId: groupId, erase: erase).encoded(), heard: heard,
      successor: successor, keeping: routes)
  }

  /// Drops the leaves of `groupId` that did not go, or `onlyUnrouted` those kept with no mailbox
  /// to go on.
  private func dropLeaves(of groupId: String, onlyUnrouted: Bool = false) async throws {
    let rows = try await leaveRows().filter {
      $0.conversationId == groupId && !(onlyUnrouted && keptRoute(in: [$0.row]) != nil)
    }
    try await store.remove(ids: rows.compactMap(\.row.id))
  }

  public func queuedLeaves() async throws -> [QueuedLeave] {
    try await leaveRows().compactMap { leave in
      guard let body = leave.inner.optNonEmptyString("body"),
        let erase = try? JSONObject(parsing: body).optBoolean("erase")
      else { return nil }
      return QueuedLeave(
        groupId: leave.conversationId, erase: erase,
        at: leave.inner.optLong("created_time", fallback: 0),
        successor: (try? JSONObject(parsing: leave.row.body))?
          .optNonEmptyString(Self.keptSuccessor))
    }
  }

  private func leaveRows() async throws -> [(
    row: SyncOutboxRecord, conversationId: String, inner: JSONObject
  )] {
    var leaves: [(SyncOutboxRecord, String, JSONObject)] = []
    for device in try await devices.ownDevices() {
      for row in try await store.pending(deviceId: device.id) {
        guard case .sent(let conversation, let inner, _) = decode(row),
          inner.optString("type") == DIDCommType.groupLeave.rawValue
        else { continue }
        leaves.append((row, conversation, inner))
      }
    }
    return leaves
  }

  public func rosterSent(groupId: String, envelope: String) async {
    let targets = await ownDevices()
    guard !targets.isEmpty, !targets.contains(where: \.main),
      let inner = SyncInner.of(envelope: envelope, createdTime: clock.currentTimeMillis),
      let body = SyncItem.sent(conv: groupId, inner: inner).encoded().serialized()
    else { return }
    do {
      for device in targets {
        try await store.enqueue(
          deviceId: device.id, kind: SyncKind.sent.rawValue, conversationId: groupId, body: body,
          now: clock.currentTimeMillis, replacing: false, capped: await routes.perConversation())
      }
    } catch {
      log.warning("A sync item could not be queued: \(errorTypeName(error))")
    }
  }

  /// Writes the rows only: a pass started here would be a task of the caller's transaction.
  /// `heard` keeps its id and time, by which a device tells an old leave.
  private func queueAction(
    groupId: String, type: DIDCommType, body: JSONObject, heard: HeardAction?,
    successor: String? = nil, keeping routes: [String: (our: String, peer: String)] = [:]
  ) async throws {
    let targets = try await devices.ownDevices()
    if heard != nil, targets.contains(where: { $0.main }) { return }
    let inner = SyncInner.inner(
      id: heard?.id ?? WireLimits.newID(), type: type.rawValue, body: body.serialized() ?? "{}",
      createdTime: heard?.at ?? clock.currentTimeMillis)
    let item = SyncItem.sent(conv: groupId, inner: inner)
    for device in targets {
      var json = item.encoded()
      if let route = routes[device.id] {
        json.put(Self.keptOurDid, route.our)
        json.put(Self.keptPeerDid, route.peer)
      }
      if let successor { json.put(Self.keptSuccessor, successor) }
      guard let text = json.serialized() else { continue }
      try await store.enqueue(
        deviceId: device.id, kind: item.kind.rawValue, conversationId: groupId, body: text,
        now: clock.currentTimeMillis, replacing: false)
    }
  }

  public func flushChat(_ conversationId: String) async {
    Task { [self] in await flush(.conversation(conversationId)) }
  }

  public func levelPicked() async {
    // Only a main device keeps one, with a device linked or not by now
    do { try await devices.forgetUntakenLevel() } catch {
      log.warning("A raise left untaken was not dropped: \(errorTypeName(error))")
    }
  }

  public func settingsChanged(name: String?, level: String?) async {
    if Self.applyingRemote || (name == nil && level == nil) { return }
    guard !(await ownDevices()).isEmpty else { return }
    try? await numbering.withLock {
      guard let rev = try? await store.nextRev("settings", now: clock.currentTimeMillis) else {
        return
      }
      // A rename saved before another may be told after it: the name in force is what leaves. A
      // level is told by one change at a time, so the caller's is the one in force
      let inForce: String? =
        if let name { (try? await store.accountName()) ?? name } else { nil }
      let nameRev: Int64? =
        if inForce != nil { (try? await store.accountNameRev()) ?? nil } else { nil }
      await queueSettings(
        SyncSettingsState(rev: rev, name: inForce, level: level, nameRev: nameRev))
    }
  }

  /// Another device named the account `name`: `keep` stores it, or answers false where the one
  /// held here is newer, and a `settings` item still queued with another name takes it, which would
  /// otherwise take it back under the rev of an answer. In one write, between two saves of ours
  /// being queued: one that read the old name is queued by then, and a later one reads the new name.
  @discardableResult
  public func takeName(
    _ name: String, in transaction: any DatabaseTransactionRunner,
    keep: @Sendable () async throws -> Bool
  ) async throws -> Bool {
    try await numbering.withLock {
      try await transaction {
        guard try await keep() else { return false }
        try await store.renameQueuedSettings(to: name)
        return true
      }
    }
  }

  /// The main device's level, said by itself and not for a change the person made: in answer to a
  /// linked device's, to one just linked and as a session starts. A linked device says nothing.
  public func tellLevel(_ level: String) async {
    let own = await ownDevices()
    guard !own.isEmpty, !own.contains(where: \.main) else { return }
    try? await numbering.withLock {
      guard let rev = try? await store.followingRev("settings", now: clock.currentTimeMillis) else {
        return
      }
      await queueSettings(SyncSettingsState(rev: rev, name: nil, level: level))
    }
  }

  /// The account's name and level, queued once more for `deviceId` alone, for one that lost the
  /// item that told them. The revision is the one already held, so a device that has both sees no
  /// change, and only what that revision can stand for goes: the name where it says when it was
  /// chosen, and the level as it was told, while it is the one in force (`levelInForce`, nil for a
  /// guess). With neither to tell, and with nothing ever told, the item still goes: a device linked
  /// earlier learns from it what every item of a main device says (`holds_unmoved`). Nothing is
  /// sent here. False when storage failed.
  func queueSettingsAgain(deviceId: String, levelInForce: String?) async -> Bool {
    do {
      return try await numbering.withLock {
        // With none held, nothing was ever told, and an item under 0 changes neither
        let rev = try await store.rev("settings")
        let nameRev: Int64? =
          if rev != nil { try await store.accountNameRev() } else { nil }
        let name: String? = if nameRev != nil { try await store.accountName() } else { nil }
        let told: Int? = if rev != nil { try await devices.sentLevel() } else { nil }
        let level = levelInForce.flatMap { inForce in
          PrivacyLevel(backupName: inForce).flatMap(PrivacyLevel.allCases.firstIndex(of:)) == told
            ? inForce : nil
        }
        return await queueFor(
          deviceId: deviceId,
          items: [
            .settings(
              SyncSettingsState(
                rev: rev ?? 0, name: name, level: level, nameRev: name == nil ? nil : nameRev))
          ], send: .later)
      }
    } catch {
      log.warning("A settings item could not be queued: \(errorTypeName(error))")
      return false
    }
  }

  private func queueSettings(_ state: SyncSettingsState) async {
    let own = await ownDevices()
    let isLinked = own.contains(where: \.main)
    let index = state.level.flatMap(PrivacyLevel.init(backupName:))
      .flatMap(PrivacyLevel.allCases.firstIndex(of:))
    do {
      // A linked device's raise is kept before it leaves: the main device may not answer it
      if isLinked, let index { try await devices.noteRaisedLevel(index, rev: state.rev) }
      try await queue(.settings(state), for: own, replacing: true, sends: nil)
      // The main device's is kept once queued, so one lost before that is told again
      if !isLinked, let index { try await devices.noteSentLevel(index) }
    } catch {
      log.warning("A settings item could not be queued: \(errorTypeName(error))")
    }
  }

  /// Queues a message of a peer the sender did not fan out to the devices of ours, for them to
  /// apply as if it had arrived. Only the main device relays. The item waits for a frame of the
  /// person in that chat: the message that brought it is no such frame.
  ///
  /// - Throws: what reading the devices or queueing the item throws: the message that brought it is
  ///   acknowledged only once the item is queued.
  func relay(
    conversationId: String, from: String, receivedAt: Int64, inner: JSONObject,
    to targets: [OwnDeviceRecord]
  ) async throws {
    try await queue(
      .recv(conv: conversationId, from: from, receivedAt: receivedAt, inner: inner),
      for: targets, replacing: false, sends: nil)
  }

  // MARK: - Passing on

  /// Queues for the other linked devices what the linked device `sender` did and this main device
  /// took: they have no pair with each other. It waits for a frame of ours or the next pass, as the
  /// item that brought it is no such frame.
  ///
  /// - Throws: what reading the devices or queueing the item throws: the frame that brought it is
  ///   acknowledged only once the item is queued.
  public func passOn(_ item: SyncItem, from sender: String) async throws {
    let inner = item.sentParts?.inner
    let type = inner?.optString("type")
    if Self.ownPaths.contains(type ?? "") { return }
    let others = try await devices.ownDevices().filter { $0.id != sender }
    // A chat delete is queued before the chat goes: nothing names its mailboxes afterwards
    var kept: [String: (our: String, peer: String)] = [:]
    if type == DIDCommType.chatDelete.rawValue, let chat = item.conversationId,
      await routes.perConversation()
    {
      for device in others {
        kept[device.id] = try await routes.pair(of: device, conversationId: chat)
      }
    }
    // Only the last of these matters
    let replacing =
      switch item {
      case .read, .settings, .picture: true
      default: false
      }
    if case .picture(let chat, _, let jpeg) = item {
      // Under the lock a picture saved here is told under: one saved since this one was taken is
      // the newer one and stays the one queued
      try await numbering.withLock { [self] in
        guard try await store.picture(of: chat)?.jpeg == jpeg else { return }
        try await queue(item, for: others, replacing: true, sends: nil, passingOn: true)
      }
      return
    }
    try await queue(
      item, for: others, replacing: replacing, sends: nil, keeping: kept, passingOn: true)
  }

  /// The DID this device speaks as in the chat `conversationId`, a group's too.
  private func ourDid(ofChat conversationId: String) async throws -> String? {
    guard let record = try await conversations.getConversationById(conversationId) else {
      return nil
    }
    return ConversationMapper.toDomainModel(record).participants.first(where: \.isCurrentUser)?
      .userId
  }

  /// Whether each chat goes on mailboxes of its own.
  func isPerConversation() async -> Bool {
    await routes.perConversation()
  }

  /// A session with a device of ours is ready on a chat's mailbox: what waited for it leaves on
  /// that mailbox, and nothing is dialled.
  public func sessionReady(ourDid: String, peerDid: String) async {
    guard await routes.perConversation() else { return }
    for device in await ownDevices() {
      let theirs = (try? await devices.devices(ownedBy: device.id)) ?? []
      guard theirs.contains(where: { $0.deviceDid.utf8.elementsEqual(peerDid.utf8) }) else {
        continue
      }
      // A session is the peer's doing as much as ours: no report goes for it
      await flush(.mailbox(ourDid, authenticatedAt: clock.currentTimeMillis, reports: false))
      return
    }
  }

  // MARK: - Linking items

  /// An item of linking, calls or payments, owed to every device that may take it, and sent now.
  /// False when it could not be stored for one of them.
  @discardableResult
  public func queueLinking(_ item: SyncItem, send: Send = .now) async -> Bool {
    // Devices that cannot be read owe nothing and are told nothing: that is not queued
    guard let own = try? await devices.ownDevices() else { return false }
    let main = !own.contains { $0.main }
    var queued = true
    for device in own
    where SyncApplier.allows(item.kind, senderIsMain: main, receiverIsMain: device.main) {
      if await !queueFor(deviceId: device.id, items: [item], send: send) { queued = false }
    }
    return queued
  }

  /// `items`, in order, owed to the one device `deviceId` only: the snapshot of a new device is
  /// for it alone. An item the device may not take, and one already queued for it, is left out.
  /// `send` says when they go. True when every item is queued or was before.
  @discardableResult
  public func queueFor(
    deviceId: String, items: [SyncItem], send: Send = .now,
    onQueued: @Sendable () -> Void = {}
  ) async -> Bool {
    let own = await ownDevices()
    guard let device = own.first(where: { $0.id == deviceId }) else { return false }
    let main = !own.contains { $0.main }
    let now = clock.currentTimeMillis
    do {
      for item in await pieces(of: items) {
        var json = Self.told(item, to: device).encoded()
        if send == .swept { json.put(Self.keptForSweep, true) }
        guard SyncApplier.allows(item.kind, senderIsMain: main, receiverIsMain: device.main),
          let body = json.serialized(),
          try await !store.holds(deviceId: device.id, body: body)
        else { continue }
        try await store.enqueue(
          deviceId: device.id, kind: item.kind.rawValue, conversationId: item.conversationId,
          body: body, now: now, replacing: false)
      }
    } catch {
      log.warning("A sync item could not be queued: \(errorTypeName(error))")
      return false
    }
    onQueued()
    switch send {
    case .now: await flush(.linking)
    case .alone: await flush(.device(deviceId))
    case .unasked: await flush(.unaskedLinking)
    case .later, .swept: break
    }
    return true
  }

  /// Stores the DID this linked device made together with the reports that tell the main device of
  /// it, in one transaction: a DID no report names would leave its chat not set up for good. Below
  /// Maximum the reports go at once. One that names a mailbox gets a time of its own, and waits for
  /// the link pair to come up by itself: it would otherwise follow the mailbox in the mediator's eyes.
  /// Reports the person `asked` for keep no time, and go with `sendAsked()`.
  func keep(
    _ device: DeviceRecord, reports: [DeviceKeys], madeFor conversation: String,
    asked: Bool = false
  ) async throws {
    let now = clock.currentTimeMillis
    var rows: [SyncOutboxRecord] = []
    for main in try await devices.ownDevices() where main.main {
      for keys in reports {
        var json = LinkItems.deviceKeys(keys).encoded()
        if asked {
          json.put(Self.keptReportAt, now)
          json.put(Self.keptReportAsked, true)
        } else if await namesMailbox(keys.did) {
          json.put(Self.keptReportAt, now + draw(Self.reportDelay))
        }
        guard let body = json.serialized() else { continue }
        rows.append(
          SyncOutboxRecord(
            deviceId: main.id, kind: SyncKind.deviceKeys.rawValue, conversationId: nil, body: body,
            queuedAt: now))
      }
    }
    try await devices.putThisDevice(device, telling: rows, madeFor: conversation)
    if !asked, !(await routes.perConversation()) { await flush(.linking) }
  }

  /// The queued reports of the DID `did` are what the person asked for: whatever their time was,
  /// they leave with the next pass that takes the items of no chat to a pair a report may go on,
  /// and move no gap. False when none is queued.
  func releaseReports(_ did: String) async throws -> Bool {
    var released = false
    let now = clock.currentTimeMillis
    for device in try await devices.ownDevices() {
      for row in try await store.pending(deviceId: device.id, conversationId: nil)
      where row.kind == SyncKind.deviceKeys.rawValue {
        var body = try JSONObject(parsing: row.body)
        guard body.optString("did").utf8.elementsEqual(did.utf8), let id = row.id else { continue }
        body.put(Self.keptReportAt, now)
        body.put(Self.keptReportAsked, true)
        guard let text = body.serialized() else { continue }
        try await store.rewrite(id: id, body: text)
        released = true
      }
    }
    return released
  }

  /// Drops the queued reports of the DID `did`, which this device keeps no more.
  func forgetReports(_ did: String) async throws {
    for device in try await devices.ownDevices() {
      let ids = try await store.pending(deviceId: device.id, conversationId: nil)
        .filter { row in
          row.kind == SyncKind.deviceKeys.rawValue
            && (try? JSONObject(parsing: row.body))?.optString("did").utf8
              .elementsEqual(did.utf8) == true
        }
        .compactMap(\.id)
      try await store.remove(ids: ids)
    }
  }

  /// Sends what the person asked for: at Maximum it may dial a link pair that is a mailbox.
  func sendAsked() async {
    await flush(.linking)
  }

  /// Whether a report of `did` names a mailbox: it then keeps a time of its own at every level.
  private func namesMailbox(_ did: String) async -> Bool {
    if await routes.perConversation() { return true }
    return await routes.isMailbox(did)
  }

  /// At Maximum a `lists` item is cut into one per root, so no frame names two chats.
  private func pieces(of items: [SyncItem]) async -> [SyncItem] {
    guard await routes.perConversation() else { return items }
    return items.flatMap { item -> [SyncItem] in
      guard item.kind == .lists, let lists = LinkItems.lists(of: item), lists.lists.count > 1
      else { return [item] }
      return lists.lists.map { list in
        LinkItems.lists(
          OwnLists(lists: [list], spares: lists.spares.filter { $0.root == list.root }))
      }
    }
  }

  /// How many items of linking are still owed to `deviceId`. A chat's item is no part of it: at
  /// Maximum it waits for a mailbox of its chat that the device may not have made yet, and a link
  /// does not wait on that.
  public func owedCount(deviceId: String) async -> Int? {
    guard let owed = try? await store.pending(deviceId: deviceId, conversationId: nil) else {
      return nil
    }
    // A report of this device's keys waits for its own time, as what a move queued waits for the
    // sweep at Maximum, and a sign-out waits for neither
    let sweeps = await routes.perConversation()
    return owed.filter { !Self.isReport($0.kind) && !(sweeps && Self.awaitsSweep($0)) }.count
  }

  /// The erase of the phone: what is kept in memory of the account's chats and devices.
  public func forgetAll() {
    let soon = state.withLock { state in
      defer {
        state.requested = []
        state.recorded = []
        state.soon = nil
        state.gone = [:]
        state.snapshot = nil
      }
      return state.soon
    }
    soon?.cancel()
  }

  /// Drops what is owed to `deviceId`: a device that is going has no use for it, and it would only
  /// hold up the `unlink` behind it.
  public func forget(deviceId: String) async {
    try? await store.clear(deviceId: deviceId)
  }

  /// Whether the mediator has taken every item of linking owed to `deviceId`.
  public func nothingOwedTo(deviceId: String) async -> Bool {
    await owedCount(deviceId: deviceId) == 0
  }

  // MARK: - Queueing

  private func ownDevices() async -> [OwnDeviceRecord] {
    (try? await devices.ownDevices()) ?? []
  }

  private func isFirstRecord(_ id: String) -> Bool {
    state.withLock { state in
      if state.recorded.contains(id) { return false }
      state.recorded.append(id)
      if state.recorded.count > Self.rememberedIds { state.recorded.removeFirst() }
      return true
    }
  }

  /// Queues `item` for each other device. `sends` is what goes out at once, behind the frame of the
  /// person that the item reports; nil for an item that waits for the next frame.
  private func queue(_ item: SyncItem, replacing: Bool, sends: Scope? = nil) async {
    do {
      try await queue(item, for: await ownDevices(), replacing: replacing, sends: sends)
    } catch {
      log.warning("A sync item could not be queued: \(errorTypeName(error))")
    }
  }

  /// `keeping` holds, by device, the mailboxes of a chat that is gone: kept with the queued item,
  /// since a restart would leave nothing that names them. With `passingOn` the item is of a linked
  /// device (`passOn`): its rows are marked, only so many of them wait, and none of them is sent
  /// from here.
  private func queue(
    _ item: SyncItem, for targets: [OwnDeviceRecord], replacing: Bool, sends: Scope?,
    keeping routes: [String: (our: String, peer: String)] = [:], passingOn: Bool = false
  ) async throws {
    if targets.isEmpty { return }
    // Nothing of a whistle is told to another device, whichever act it was
    if let chat = item.conversationId,
      try await conversations.getConversationById(chat)?.type == ConversationType.whistle.rawValue
    {
      return
    }
    // A passed on message that is gone here already is not kept: nothing would take it out later
    var author: String?
    if passingOn, item.sentParts != nil, let chat = item.conversationId {
      author = try await ourDid(ofChat: chat)
    }
    let now = clock.currentTimeMillis
    // At Maximum the copies of a chat may wait for weeks, so there is a limit to them
    let capped = await self.routes.perConversation()
    for device in targets {
      let route = routes[device.id]
      let body: @Sendable (String?) -> String? = { queued in
        guard let merged = Self.merged(item, with: queued, passingOn: passingOn) else { return nil }
        var json = Self.told(merged, to: device).encoded()
        // A row that holds something of ours too stays owed as ours
        if passingOn && queued.map(Self.isRelayed) != false { json.put(Self.relayed, Int64(1)) }
        if let route {
          json.put(Self.keptOurDid, route.our)
          json.put(Self.keptPeerDid, route.peer)
        }
        return json.serialized()
      }
      if replacing {
        try await store.replace(
          deviceId: device.id, kind: item.kind.rawValue, conversationId: item.conversationId,
          now: now, body: body)
      } else if let body = body(nil) {
        // The frame that brought it may run again
        if passingOn, try await store.holds(deviceId: device.id, body: body) { continue }
        try await store.enqueue(
          deviceId: device.id, kind: item.kind.rawValue, conversationId: item.conversationId,
          body: body, now: now, replacing: false, capped: capped, author: author)
      }
      if passingOn {
        try await store.trimRelayed(deviceId: device.id, keep: Self.maxRelayed)
      }
    }
    if passingOn { return }
    if let sends {
      Task { [self] in await flush(sends) }
    } else {
      await flushSoon()
    }
  }

  /// Below Maximum the items that wait for a frame leave after `flushDebounce`, one pass for all
  /// that came in meanwhile: the other devices should not be a whole conversation behind. At Maximum
  /// they wait for a frame of their chat, since a frame of their own would tell the mediator when a
  /// chat was opened or muted.
  private func flushSoon() async {
    if await routes.perConversation() { return }
    state.withLock { held in
      if held.soon != nil { return }
      held.soon = Task { [self, sleeper] in
        try? await sleeper.sleep(for: Self.flushDebounce)
        state.withLock { $0.soon = nil }
        if !Task.isCancelled { await flush() }
      }
    }
  }

  /// Said in every settings item a main device makes for a linked one, whatever made it: a
  /// report of a chat that has not moved to a mailbox yet is kept until it has (`holds_unmoved`).
  private static func told(_ item: SyncItem, to device: OwnDeviceRecord) -> SyncItem {
    guard case .settings(let state) = item, !device.main else { return item }
    return .settings(
      SyncSettingsState(
        rev: state.rev, name: state.name, level: state.level, nameRev: state.nameRev,
        holdsUnmoved: true))
  }

  /// `item` as it is queued for `device`: a `read` takes the later `until` and names the messages
  /// of both it and the one queued, a `settings` keeps the members the queued one holds and this one does not; nil when the queued
  /// item already says it. `passingOn` tells that `item` is what a linked device did.
  private static func merged(_ item: SyncItem, with queued: String?, passingOn: Bool) -> SyncItem? {
    switch item {
    case .read(let conv, let until, let ids):
      guard case .read(_, let before, let beforeIds)? = decode(queued) else { return item }
      let old = beforeIds ?? []
      let new = ids ?? []
      let named = Set(old.map { Array($0.utf8) })
      if before >= until && new.allSatisfy({ named.contains(Array($0.utf8)) }) { return nil }
      return .read(
        conv: conv, until: max(before, until),
        newestOf: before <= until ? old + new : new + old)
    case .settings(let state):
      guard case .settings(let before)? = decode(queued) else { return item }
      let next = joined(before, state)
      // The level this main device says keeps the revision it was said with: a name passed on
      // from a linked device must not lift it. A name with no revision of its own is ordered by
      // the item's, and goes under that one
      let queuedRelayed = queued.map(isRelayed) == true
      guard passingOn || queuedRelayed else { return .settings(next) }
      let (said, passed) = passingOn ? (before, state) : (state, before)
      guard said.level != nil, passed.name == nil || passed.nameRev != nil else {
        return .settings(next)
      }
      return .settings(
        SyncSettingsState(rev: said.rev, name: next.name, level: next.level, nameRev: next.nameRev))
    default:
      return item
    }
  }

  /// One state for the queued `waiting` and `next`: what the later of the two says, and from the
  /// other what that one does not. Of two names that say when they were chosen, the one chosen last.
  private static func joined(_ waiting: SyncSettingsState, _ next: SyncSettingsState)
    -> SyncSettingsState
  {
    let (earlier, later) = next.rev >= waiting.rev ? (waiting, next) : (next, waiting)
    var named = later.name != nil ? later : earlier
    if later.name != nil, earlier.name != nil, let before = earlier.nameRev,
      let after = later.nameRev, before > after
    {
      named = earlier
    }
    return SyncSettingsState(
      rev: later.rev, name: named.name, level: later.level ?? earlier.level, nameRev: named.nameRev)
  }

  private static func isRelayed(_ body: String) -> Bool {
    (try? JSONObject(parsing: body))?.has(relayed) == true
  }

  private static func decode(_ body: String?) -> SyncItem? {
    body.flatMap { try? JSONObject(parsing: $0) }.flatMap(SyncItem.decode)
  }

  private func decode(_ row: SyncOutboxRecord) -> SyncItem? { Self.decode(row.body) }

  // MARK: - Sending

  /// A frame of a link pair was taken. Where it arrived on that pair's mailbox, what the pair owes
  /// leaves on it: that one mailbox, and nothing is dialled.
  public func linkPairHeard() async {
    guard let did = MailboxReach.current?.mailbox,
      await ownDevices().contains(where: { $0.linkOurDid.utf8.elementsEqual(did.utf8) })
    else { return }
    guard await routes.perConversation() else { return }
    await flush(.heard(did))
  }

  /// A frame the person wrote went to `peerDid`: the items owed to the other devices go behind it,
  /// and at Maximum only those of the chat the frame belongs to. The frames to our own devices are
  /// no such frame.
  public func frameWent(to peerDid: String) {
    Task { [self] in
      let own = await ownDevices()
      if own.isEmpty || own.contains(where: { $0.linkPeerDid == peerDid }) { return }
      guard await routes.perConversation() else {
        await flush()
        return
      }
      if let conversation = await routes.conversation(ofPeer: peerDid) {
        await flush(.conversation(conversation))
      }
    }
  }

  /// Sends what is queued, oldest first, except what goes on an isolated mailbox: the pass at
  /// connect.
  public func flush() async {
    await flush(.all)
  }

  public func flush(mailbox did: String, authenticatedAt: Int64) async {
    // Below Maximum a pass sends everything whatever its scope, and a mailbox left over from it
    // is no trigger of the link pair
    guard await routes.perConversation() else { return }
    await flush(.mailbox(did, authenticatedAt: authenticatedAt, reports: SweptLinkUp.active))
  }

  /// Since when a report of this device's keys could go on a link pair that is a mailbox, and our
  /// DID of that pair; nil where none could now. Such a report waits for a link-up of the sweep.
  public func overdueReport() async -> (pair: String, since: Int64)? {
    do {
      for device in try await devices.ownDevices() {
        let our = device.linkOurDid
        guard await routes.isIsolated(our), try await gapPassed(our) else { continue }
        var since: Int64?
        let pending = try await store.pending(deviceId: device.id, conversationId: nil)
        for row in await reportsOfMailboxes(pending) {
          since = min(since ?? .max, try await releaseTime(of: row))
        }
        guard let since else { continue }
        let from = max(since, try await store.rev(Self.reportGapPrefix + our) ?? 0)
        if from <= clock.currentTimeMillis { return (our, from) }
      }
    } catch {
      log.warning("A key report could not be timed: \(errorTypeName(error))")
    }
    return nil
  }

  /// Sends what is queued to each device within `scope`. A pass that finds another running leaves
  /// its request to that one.
  func flush(_ requested: Scope) async {
    // Only the person's own leave or act in linking brings a link up: one carried out for what
    // arrived does not
    var scope: Scope =
      switch (requested, MailboxReach.current) {
      case (.leaving(let id), .some): .conversation(id)
      case (.linking, .some(let reach)), (.device, .some(let reach)): .reached(reach.mailbox)
      default: requested
      }
    // Below Maximum a pass sends everything whatever its scope. One a mailbox's frame caused says
    // which mailbox, and holds back what was passed on
    if let mailbox = MailboxReach.current?.mailbox, !(await routes.perConversation()) {
      scope = .reached(mailbox)
    }
    let asked = scope
    let mine = state.withLock { state -> Bool in
      if state.running {
        state.requested.insert(asked)
        return false
      }
      state.running = true
      state.requested = [asked]
      return true
    }
    if !mine { return }
    while true {
      let scopes = state.withLock { state -> Set<Scope> in
        defer { state.requested = [] }
        return state.requested
      }
      // What a pass may send is its scope, whoever happens to run it
      for scope in scopes {
        await MailboxReach.$current.withValue(nil) { await pass(scope) }
      }
      let again = state.withLock { state -> Bool in
        if !state.requested.isEmpty { return true }
        state.running = false
        return false
      }
      if !again { break }
    }
  }

  private func pass(_ scope: Scope) async {
    guard await dropCallWords() else { return }
    do {
      try await store.dropStaleCopies(now: clock.currentTimeMillis)
      try await devices.pruneNewChats()
      try await devices.pruneMovedRoots()
      try await devices.pruneRingKeyTimes()
    } catch {
      log.warning("Old queued copies were not dropped: \(errorTypeName(error))")
    }
    // A note to self goes to every other device: their link pairs take it a gap apart
    if case .conversation(let id) = scope, id == Conversation.noteToSelfSyncId {
      await spreadLinkPairs()
    }
    var targets = await ownDevices()
    if case .device(let id) = scope, await routes.perConversation() {
      targets = targets.filter { $0.id == id }
    }
    for device in targets where !device.linkPeerDid.isEmpty {
      switch await deliver(to: device, within: scope) {
      case .held: return
      case .moveOn: continue
      }
    }
  }

  /// Tells of the link pairs that are mailboxes and owe something, where there is more than one.
  private func spreadLinkPairs() async {
    var pairs: [String] = []
    for device in await ownDevices() where !device.linkPeerDid.isEmpty {
      if await routes.isIsolated(device.linkOurDid),
        (try? await store.waiting(deviceId: device.id))?.isEmpty == false
      {
        pairs.append(device.linkOurDid)
      }
    }
    if pairs.count > 1 { spread(pairs) }
  }

  private enum Outcome { case moveOn, held }

  /// At Maximum the rows of each chat go between that chat's mailboxes of the two devices, one chat
  /// to a frame; the rest goes on the link pair, one root to a frame. Only the rows of the chats
  /// this pass may write are read: a chat that waits for its mailbox may hold many. Of the reports
  /// of this device's keys a pass takes one at most (`reportDue`).
  private func deliver(to device: OwnDeviceRecord, within allowed: Scope) async -> Outcome {
    let awaitsSnapshot = awaitsSnapshot(device)
    guard await routes.perConversation() else {
      guard var rows = try? await store.pending(deviceId: device.id) else { return .moveOn }
      if awaitsSnapshot { rows = rows.filter { $0.conversationId == nil } }
      // A pair still bound as a mailbox makes a pass behind a frame it brought: what was passed on
      // waits, so that frame gets no echo
      if case .reached(.some) = allowed { rows = rows.filter { !Self.isRelayed($0.body) } }
      if rows.isEmpty { return .moveOn }
      // A report of a mailbox keeps its time and its gap at every level: all of them going at
      // once after the level was lowered would tie those mailboxes together
      var timed: [SyncOutboxRecord] = []
      for row in rows where !Self.isAsked(row) {
        if await isTimed(row) { timed.append(row) }
      }
      let due = await dueReport(among: timed, on: device.linkOurDid, by: clock.currentTimeMillis)
      let held = Set(timed.compactMap(\.id).filter { $0 != due })
      return await send(
        rows.filter { !held.contains($0.id ?? 0) }, from: device.linkOurDid, to: device.linkPeerDid)
    }
    await dropPlainReports(to: device)
    // What else a link pair's mailbox owes goes behind a note to self, so the note goes first
    let note = "conv:\(Conversation.noteToSelfSyncId)"
    let behindNote: Bool =
      if case .conversation(let id) = allowed {
        id == Conversation.noteToSelfSyncId
      } else {
        false
      }
    var scopes = await scopes(
      of: device, noChat: behindNote || Self.admits(allowed, key: "root:"))
    if behindNote { scopes = scopes.filter { $0.key == note } + scopes.filter { $0.key != note } }
    // Read once, and only when a chat has no mailboxes of its own any more
    var kept: [String: (our: String, peer: String)]?
    let report = await reportDue(to: device, within: allowed)
    for waiting in scopes
    where Self.admits(allowed, key: waiting.key)
      || (behindNote && !waiting.key.hasPrefix("conv:"))
    {
      let key = waiting.key
      if waiting.conversation != nil && awaitsSnapshot { continue }
      var route = (our: device.linkOurDid, peer: device.linkPeerDid)
      // The note is no chat's mailbox: its items go on the link pair, behind a frame of their own
      if let conversation = waiting.conversation, conversation != Conversation.noteToSelfSyncId {
        let standing = try? await routes.pair(of: device, conversationId: conversation)
        let gone = state.withLock { $0.gone[conversation]?[device.id] }
        var pair = standing ?? gone
        if pair == nil {
          if kept == nil { kept = await keptRoutes(deviceId: device.id) }
          pair = kept?[conversation]
        }
        // The rows wait for the chat's mailboxes of both devices
        guard let pair else { continue }
        route = pair
      }
      // On the link pair a chat's items go behind the snapshot that brings the chat
      if waiting.conversation != nil && route == (device.linkOurDid, device.linkPeerDid),
        (try? await store.queued(
          deviceId: device.id, kind: SyncKind.snapshot.rawValue, conversationId: nil)) != nil
      {
        continue
      }
      let isolated = await routes.isIsolated(route.our)
      var dial = false
      switch allowed {
      // The note is the person's own message, on the link pair
      case .conversation:
        dial = behindNote && key == note
        if behindNote && key != note && !isolated { continue }
      case .leaving, .linking, .device: dial = true
      case .all, .unaskedLinking:
        if isolated { continue }
      // A pair that is no mailbox is written for a mailbox's work never: the frame of the main
      // account would follow it
      case .reached(let did):
        if let did {
          if !isolated || !did.utf8.elementsEqual(route.our.utf8) { continue }
        } else if isolated {
          continue
        }
      case .mailbox(let did, _, _), .heard(let did):
        if !isolated || !route.our.utf8.elementsEqual(did.utf8) { continue }
      }
      var group = waiting.rows
      if let conversation = waiting.conversation {
        group =
          (try? await store.pending(deviceId: device.id, conversationId: conversation)) ?? []
      }
      // What the person asked for waits for no time, only for a pair a report may go on
      group = group.filter {
        !Self.isReport($0.kind) || $0.id == report || (isolated && Self.isAsked($0))
      }
      // The report was picked by its own time: a clock set back would otherwise hold it for good
      if case .mailbox(_, let authenticatedAt, _) = allowed {
        group = group.filter { $0.id == report || $0.queuedAt <= authenticatedAt }
      }
      if isolated { group = group.filter { mayLeave($0, in: allowed) } }
      if group.isEmpty { continue }
      let outcome = await NoMailboxDial.$active.withValue(!dial) {
        await send(group, from: route.our, to: route.peer)
      }
      // A link that is down holds back what goes on it, and no other
      if outcome == .held && !isolated { return .held }
    }
    return .moveOn
  }

  private static func awaitsSweep(_ row: SyncOutboxRecord) -> Bool {
    (try? JSONObject(parsing: row.body))?.has(keptForSweep) == true
  }

  /// Whether a pass of `scope` may put `row` on a mailbox pair: what a move queued (`Send.swept`)
  /// waits for a link-up of the sweep.
  private func mayLeave(_ row: SyncOutboxRecord, in scope: Scope) -> Bool {
    guard Self.awaitsSweep(row) else { return true }
    guard case .mailbox(_, _, let swept) = scope else { return false }
    return swept || clock.currentTimeMillis - row.queuedAt >= Self.reportLate.upperBound
  }

  /// The report of this device's keys a pass of `scope` sends to `device` at Maximum, if any. It
  /// goes when the link of the pair came up for the sweep: anything else would tie it in time to
  /// what caused the pass. A report that is late by days goes with any link-up of the pair. A pair
  /// that is no mailbox carries none here.
  private func reportDue(to device: OwnDeviceRecord, within scope: Scope) async -> Int64? {
    let our = device.linkOurDid
    guard case .mailbox(let did, let authenticatedAt, let swept) = scope,
      did.utf8.elementsEqual(our.utf8)
    else { return nil }
    let pending = (try? await store.pending(deviceId: device.id, conversationId: nil)) ?? []
    let rows = await reportsOfMailboxes(pending).filter { !Self.isAsked($0) }
    if !swept, !(await isLate(rows, on: our)) { return nil }
    return await dueReport(among: rows, on: our, by: authenticatedAt)
  }

  /// At Maximum a report of a DID that is no mailbox, queued below it, does not leave: the main
  /// device would name that DID beside the chat's mailbox. It goes with its DID, so the chat can be
  /// asked for again, which makes a mailbox. nyx-android's `droppedAsPlain`.
  private func dropPlainReports(to device: OwnDeviceRecord) async {
    do {
      for row in try await store.pending(deviceId: device.id, conversationId: nil)
      where row.kind == SyncKind.deviceKeys.rawValue {
        let body = try JSONObject(parsing: row.body)
        let did = body.optString("did")
        if body.optBoolean("mailbox") { continue }
        if await routes.isMailbox(did) { continue }
        // The DID first: a report left by a process that ends here is dropped by the next pass
        try await devices.forgetThisDevice(did)
        try await forgetReports(did)
      }
    } catch {
      log.warning("A key report of no mailbox was not dropped: \(errorTypeName(error))")
    }
  }

  /// The reports among `rows` that may be told at Maximum: the closings, and the keys of a DID
  /// that is a mailbox. Keys of one made below it are not told of here.
  private func reportsOfMailboxes(_ rows: [SyncOutboxRecord]) async -> [SyncOutboxRecord] {
    var reports: [SyncOutboxRecord] = []
    for row in rows where Self.isReport(row.kind) {
      if row.kind == SyncKind.deviceKeys.rawValue {
        guard let body = try? JSONObject(parsing: row.body),
          await routes.isMailbox(body.optString("did"))
        else { continue }
      }
      reports.append(row)
    }
    return reports
  }

  /// Whether one of `reports` could have gone for as long as was drawn for their link pair `our`.
  private func isLate(_ reports: [SyncOutboxRecord], on our: String) async -> Bool {
    do {
      var since: Int64?
      for row in reports { since = min(since ?? .max, try await releaseTime(of: row)) }
      guard let since else { return false }
      let from = max(since, try await store.rev(Self.reportGapPrefix + our) ?? 0)
      let key = Self.reportLatePrefix + our
      var late = try await store.rev(key) ?? 0
      if !Self.reportLate.contains(late) {
        late = draw(Self.reportLate)
        try await store.putRev(key, late)
      }
      return clock.currentTimeMillis - from >= late
    } catch {
      log.warning("A key report could not be timed: \(errorTypeName(error))")
      return false
    }
  }

  /// Whether a queued row of `kind` names this device's DIDs: a report of its keys or of their
  /// closings.
  private static func isReport(_ kind: String) -> Bool {
    SyncKind(rawValue: kind).map(LinkItems.isReport) == true
  }

  private static func isAsked(_ row: SyncOutboxRecord) -> Bool {
    row.kind == SyncKind.deviceKeys.rawValue
      && (try? JSONObject(parsing: row.body))?.has(keptReportAsked) == true
  }

  /// Whether `row` is a report that keeps a time of its own.
  private func isTimed(_ row: SyncOutboxRecord) async -> Bool {
    guard Self.isReport(row.kind),
      let body = try? JSONObject(parsing: row.body)
    else { return false }
    if body.has(Self.keptReportAt) { return true }
    return await namesMailbox(body.optString("did"))
  }

  /// One of `reports` whose time has come by `latest`, drawn so that their order tells nothing, on a
  /// link pair of `our` whose last report is a gap old.
  private func dueReport(among reports: [SyncOutboxRecord], on our: String, by latest: Int64) async
    -> Int64?
  {
    if reports.isEmpty { return nil }
    do {
      guard try await gapPassed(our) else { return nil }
      var due: [Int64] = []
      for row in reports {
        if let id = row.id, try await releaseTime(of: row) <= latest { due.append(id) }
      }
      return due.isEmpty ? nil : due[Int(draw(0...Int64(due.count - 1)))]
    } catch {
      log.warning("A key report could not be timed: \(errorTypeName(error))")
      return nil
    }
  }

  private func gapPassed(_ our: String) async throws -> Bool {
    let now = clock.currentTimeMillis
    let key = Self.reportGapPrefix + our
    guard let until = try await store.rev(key) else { return true }
    // A clock set back leaves a time no draw gives, and no report would go again
    if until - now > Self.reportGap.upperBound {
      try await store.putRev(key, now + draw(Self.reportGap))
      return false
    }
    return until <= now
  }

  /// When the report in `row` may go. One without a time, or with one no draw gives, gets one.
  private func releaseTime(of row: SyncOutboxRecord) async throws -> Int64 {
    var body = try JSONObject(parsing: row.body)
    let now = clock.currentTimeMillis
    let kept = body.has(Self.keptReportAt)
    let at = body.optLong(Self.keptReportAt)
    if kept && at - now <= Self.reportDelay.upperBound { return at }
    let drawn = (kept ? now : row.queuedAt) + draw(Self.reportDelay)
    body.put(Self.keptReportAt, drawn)
    if let id = row.id, let text = body.serialized() { try await store.rewrite(id: id, body: text) }
    return drawn
  }

  /// What goes in frames of its own: a chat, whose rows are read once it is known they may go, or
  /// the rows of one root among those of no chat.
  private struct Waiting {
    var key: String
    var conversation: String?
    var oldest: Int64
    var rows: [SyncOutboxRecord] = []
  }

  /// The scopes `device` has rows queued in, in the order their oldest rows were queued.
  private func scopes(of device: OwnDeviceRecord, noChat: Bool) async -> [Waiting] {
    var scopes: [Waiting] = []
    for chat in (try? await store.waiting(deviceId: device.id)) ?? [] {
      if let conversation = chat.conversationId {
        scopes.append(
          Waiting(key: "conv:\(conversation)", conversation: conversation, oldest: chat.oldestId))
      } else if noChat {
        let rows = (try? await store.pending(deviceId: device.id, conversationId: nil)) ?? []
        var byRoot: [String: Int] = [:]
        for row in rows {
          let key = scope(of: row)
          if let index = byRoot[key] {
            scopes[index].rows.append(row)
          } else {
            byRoot[key] = scopes.count
            scopes.append(Waiting(key: key, oldest: row.id ?? 0, rows: [row]))
          }
        }
      }
    }
    return scopes.sorted { $0.oldest < $1.oldest }
  }

  /// The mailboxes the queued rows of the chats that are gone keep, by chat.
  private func keptRoutes(deviceId: String) async -> [String: (our: String, peer: String)] {
    var routes: [String: (our: String, peer: String)] = [:]
    for row in (try? await store.keptRouteRows(deviceId: deviceId)) ?? [] {
      if let conversation = row.conversationId {
        routes[conversation] = keptRoute(in: [row])
      }
    }
    return routes
  }

  /// Members of a queued item that stay on this phone: a frame carries an item's own members and
  /// no other.
  private static let keptOurDid = "kept_our_did"
  private static let keptPeerDid = "kept_peer_did"
  /// Who a queued leave's group is handed to.
  private static let keptSuccessor = "kept_successor"
  /// When a report may go.
  static let keptReportAt = "kept_report_at"
  /// On a report the person asked for.
  static let keptReportAsked = "kept_report_asked"
  /// On what a move queued (`Send.swept`).
  static let keptForSweep = "kept_for_sweep"
  /// The `sync_revs` key prefix of when the next report may go on a link pair, by our DID.
  private static let reportGapPrefix = "report-gap:"
  /// The `sync_revs` key prefix of the wait drawn for the next late report of a link pair.
  private static let reportLatePrefix = "report-late:"

  private func keptRoute(in rows: [SyncOutboxRecord]) -> (our: String, peer: String)? {
    for row in rows {
      guard let body = try? JSONObject(parsing: row.body),
        let our = body.optNonEmptyString(Self.keptOurDid),
        let peer = body.optNonEmptyString(Self.keptPeerDid)
      else { continue }
      return (our, peer)
    }
    return nil
  }

  /// Whether a pass of `scope` may send the rows under `key`: any of them, those of the one chat,
  /// or those of linking. `deliver` narrows it further by the mailbox they would go on.
  private static func admits(_ scope: Scope, key: String) -> Bool {
    switch scope {
    case .all, .mailbox, .heard: true
    case .conversation(let id), .leaving(let id): key == "conv:\(id)"
    case .linking, .device, .unaskedLinking, .reached: !key.hasPrefix("conv:")
    }
  }

  /// What one frame may carry at Maximum: the items of one chat, or the linking items of one root,
  /// or the rest.
  private func scope(of row: SyncOutboxRecord) -> String {
    if let conversation = row.conversationId { return "conv:\(conversation)" }
    guard let body = try? JSONObject(parsing: row.body) else { return "other" }
    let root =
      body.optNonEmptyString("root")
      ?? body.optJSONArray("lists")?.optJSONObject(0)?.optNonEmptyString("root")
      ?? body.optJSONArray("spares")?.optJSONObject(0)?.optNonEmptyString("root")
    return "root:\(root ?? "")"
  }

  private func startGap(_ our: String) async {
    do {
      try await store.putRev(
        Self.reportGapPrefix + our, clock.currentTimeMillis + draw(Self.reportGap))
      try await store.putRev(Self.reportLatePrefix + our, 0)
    } catch {
      log.warning("The gap after a key report was not kept: \(errorTypeName(error))")
    }
  }

  private func send(_ rows: [SyncOutboxRecord], from ourDid: String, to peerDid: String) async
    -> Outcome
  {
    var undecodable: [Int64] = []
    var frames: [(ids: [Int64], items: [SyncItem])] = []
    var current: (ids: [Int64], items: [SyncItem], bytes: Int) = ([], [], 0)
    let asked = Set(rows.filter(Self.isAsked).compactMap(\.id))
    for row in rows {
      guard let id = row.id else { continue }
      guard var item = decode(row) else {
        undecodable.append(id)
        continue
      }
      var bytes = row.body.utf8.count
      // What a row keeps for this phone does not travel
      if case .linking(let kind, var body) = item {
        body.remove(Self.keptForSweep)
        item = .linking(kind, body)
      }
      // A report's time stays on this phone. One that keeps the rules of a mailbox is filled to one
      // size: its own would tell how many members a group has
      if case .linking(let kind, var report) = item, LinkItems.isReport(kind) {
        report.remove(Self.keptReportAt)
        report.remove(Self.keptReportAsked)
        item = .linking(kind, report)
        if await isTimed(row) {
          item = LinkItems.filled(item)
          bytes = LinkItems.reportBytes
        }
      }
      if !current.items.isEmpty && current.bytes + bytes > Self.maxFrameBytes {
        frames.append((current.ids, current.items))
        current = ([], [], 0)
      }
      current.ids.append(id)
      current.items.append(item)
      current.bytes += bytes
    }
    if !current.items.isEmpty { frames.append((current.ids, current.items)) }
    try? await store.remove(ids: undecodable)

    for frame in frames {
      let envelope = SyncBody.frameOf(frame.items, from: ourDid, to: peerDid)
      let result: WireResult
      do {
        result = try await wire.send(envelope: envelope, from: ourDid, to: peerDid)
      } catch {
        return .held
      }
      // It left, or may have: the next report of this pair waits
      // Reports the person asked for move no gap
      if [.acked, .refused, .unconfirmed].contains(result),
        zip(frame.ids, frame.items).contains(where: {
          LinkItems.isReport($1.kind) && !asked.contains($0)
        })
      {
        await startGap(ourDid)
      }
      switch result {
      case .acked, .refused:
        try? await store.remove(ids: frame.ids)
      case .noSession, .unconfirmed, .unpaid:
        return .moveOn
      case .held:
        return .held
      }
    }
    return .moveOn
  }
}

// MARK: - Calls handled on this device

/// Whether a word about a call may leave this device. At a level that uses Tor, and for a call on a
/// mailbox, none is queued or sent: a frame of the account as the person turns a call down or joins
/// it would tie the two.
public struct CallWordGate: Sendable {
  /// Whether the level uses Tor. A level that cannot be read counts as one that does.
  public var usesTor: @Sendable () -> Bool
  /// Whether the level is Standard for good: chosen and read, with no change of it running or
  /// waiting.
  public var isStandardSettled: @Sendable () -> Bool
  /// Whether `did` of ours, the one the call is on, is a mailbox. A registry that cannot tell
  /// counts it as one.
  public var isMailbox: @Sendable (_ did: String) async -> Bool

  public init(
    usesTor: @escaping @Sendable () -> Bool,
    isStandardSettled: @escaping @Sendable () -> Bool,
    isMailbox: @escaping @Sendable (String) async -> Bool
  ) {
    self.usesTor = usesTor
    self.isStandardSettled = isStandardSettled
    self.isMailbox = isMailbox
  }
}

extension SyncOutbox {
  /// How long after a call began the other devices may still ring for it.
  static let callWordMaxAgeMs: Int64 = 45_000

  /// Opens the words about calls, which none leaves without.
  public func sendingCallWords(_ gate: CallWordGate) -> SyncOutbox {
    callWordGate.withLock { $0 = gate }
    return self
  }

  /// Tells the other devices that the person turned down, or joined, the call of `word`, on the
  /// chat `conversationId` where we are `ourDid`, so they stop ringing for it. Nothing is told of a
  /// call that began `ageMs` ago where that is longer than the others still ring.
  public func callHandled(
    _ word: CallHandledBody, conversationId: String, ourDid: String, ageMs: Int64
  ) async {
    guard ageMs <= Self.callWordMaxAgeMs, await maySendCallWord(ourDid: ourDid),
      let body = word.encoded().serialized()
    else { return }
    let inner = SyncInner.inner(
      id: WireLimits.newID(), type: DIDCommType.gcallHandled.rawValue, body: body,
      createdTime: clock.currentTimeMillis)
    await queueLinking(.sent(conv: conversationId, inner: inner))
  }

  /// The main device passes the word of a linked device on to its other linked devices, which have
  /// no pair with it.
  public func passOnCallWord(
    _ inner: JSONObject, conversationId: String, ourDid: String, except deviceId: String
  ) async {
    guard await maySendCallWord(ourDid: ourDid) else { return }
    var isOwed = false
    for device in await ownDevices() where device.id != deviceId && !device.main {
      let item = SyncItem.sent(conv: conversationId, inner: inner)
      if await queueFor(deviceId: device.id, items: [item], send: .later) { isOwed = true }
    }
    // Queued in the order the words came; the send goes apart, as the next inbound message waits
    // for this call
    if isOwed { Task { [self] in await flush(.linking) } }
  }

  private func maySendCallWord(ourDid: String) async -> Bool {
    guard let gate = callWordGate.withLock({ $0 }), !gate.usesTor(), gate.isStandardSettled()
    else { return false }
    return !(await gate.isMailbox(ourDid))
  }

  /// While Tor is in use no word about a call leaves: one that was queued before it is dropped.
  /// False where that could not be done, and then nothing of the queue is to be sent.
  private func dropCallWords() async -> Bool {
    guard callWordGate.withLock({ $0 })?.usesTor() == true else { return true }
    do {
      try await store.removeCallWords()
      return true
    } catch {
      log.warning("A word about a call was not dropped: \(errorTypeName(error))")
      return false
    }
  }
}
