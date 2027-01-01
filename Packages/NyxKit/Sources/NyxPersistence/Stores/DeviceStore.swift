import Foundation
import GRDB
import NyxDomain
import NyxProtocol

/// What `DeviceStore.apply(_:devices:now:)` did with a signed list.
public enum DeviceListOutcome: Sendable, Hashable {
  /// The list is stored. `removed` are the devices the root's earlier list named and this one does
  /// not: they are retired, and the caller drops their sessions.
  case applied(removed: [String])
  /// The stored list of the root has the same or a higher version.
  case notNewer
  /// A device of the list is in the retired set of its root, or belongs to another root.
  case refused
}

/// What the seats of a group call are read from.
public struct DeviceSeatFacts: Sendable, Equatable, CustomStringConvertible {
  /// Every device row and list, as one line each.
  public let devices: [String]
  /// The identity keys pinned for our DID, by peer DID.
  public let peerKeys: [String: Data]

  public var description: String {
    "DeviceSeatFacts(devices: \(devices.count), peers: \(peerKeys.count))"
  }
}

/// A chat that does not work on a linked device yet: an active direct chat or a group we are in,
/// where it has no DID of its own, or one the main device's list does not name.
public struct ChatWithoutDevice: Sendable, Equatable {
  /// It is being set up: it has its DID, or it came after the link and waits for its mailbox
  /// (`DeviceStore.newChats()`).
  public let queued: Bool
  /// Our DID of the chat while no list of the main device names it.
  public let unnamed: String?
  /// When the person asked for the chat, once its DID was made.
  public let askedAt: Int64?

  public init(queued: Bool, unnamed: String? = nil, askedAt: Int64? = nil) {
    self.queued = queued
    self.unnamed = unnamed
    self.askedAt = askedAt
  }
}

/// What the chats of a linked device offer a call by.
public struct CallChats: Sendable, Equatable {
  /// As `observeChatsWithoutDevice`.
  public let missing: [String: ChatWithoutDevice]
  /// The DID this device speaks as in each active chat where it has one of its own.
  public let ownDids: [String: String]
  /// As `mainLevel()`.
  public let mainLevel: Int?
}

/// The device tables (`device_lists`, `devices`, `spares_in`, `spares_out`, `own_devices`): what a
/// device knows of the devices of each root, its own account's included.
public struct DeviceStore: Sendable {
  let database: NyxDatabase

  public init(database: NyxDatabase) {
    self.database = database
  }

  // MARK: - Lists

  public func list(root: String) async throws -> DeviceListRecord? {
    try await database.read { db in
      try DeviceListRecord.fetchOne(
        db, sql: "SELECT * FROM device_lists WHERE root_did = :root", arguments: ["root": root])
    }
  }

  /// Stores `list` and the devices it names, in one transaction, when its version is higher than
  /// the stored one and no device of it is retired under the root or listed under another root.
  /// A device of the root's earlier list that `devices` leaves out is retired at `now`.
  ///
  /// A device that an earlier `devices` row filed under another root, and that nobody vouched for
  /// yet, is taken over when the list came in band from that device itself (`vouchedBy`): the first
  /// claim stands against everything else. Given `ourDid`, the sessions of the retired devices are
  /// dropped and the keys of the listed ones pinned in the same transaction.
  public func apply(
    _ list: DeviceListRecord, devices: [DeviceRecord], now: Int64, ourDid: String? = nil,
    vouchedBy: String? = nil
  ) async throws -> DeviceListOutcome {
    try await database.write { db in
      let stored = try Int64.fetchOne(
        db, sql: "SELECT version FROM device_lists WHERE root_did = :root",
        arguments: ["root": list.rootDid])
      if let stored, stored >= list.version { return .notNewer }
      for device in devices {
        let held = try DeviceRecord.fetchOne(
          db, sql: "SELECT * FROM devices WHERE device_did = :did",
          arguments: ["did": device.deviceDid])
        guard let held else { continue }
        if held.retiredAt != nil { return .refused }
        let vouched = held.provisional && device.deviceDid == vouchedBy
        if held.rootDid != list.rootDid && !vouched { return .refused }
      }
      let removed = try Self.retireUnnamed(db, root: list.rootDid, devices: devices, now: now)
      try list.insert(db, onConflict: .replace)
      try Self.put(db, devices, vouchedBy: vouchedBy)
      if let ourDid { try Self.dropAndPin(db, removed: removed, devices: devices, ourDid: ourDid) }
      return .applied(removed: removed)
    }
  }

  private static func retireUnnamed(
    _ db: Database, root: String, devices: [DeviceRecord], now: Int64
  ) throws -> [String] {
    let named = Set(devices.map(\.deviceDid))
    var removed: [String] = []
    for held in try DeviceRecord.fetchAll(
      db, sql: "SELECT * FROM devices WHERE root_did = :root AND retired_at IS NULL",
      arguments: ["root": root]) where !named.contains(held.deviceDid)
    {
      try db.execute(
        sql: "UPDATE devices SET retired_at = :now WHERE device_did = :did",
        arguments: ["now": now, "did": held.deviceDid])
      removed.append(held.deviceDid)
    }
    return removed
  }

  /// Files the listed devices. One stays provisional until the device itself vouched for its DID.
  private static func put(_ db: Database, _ devices: [DeviceRecord], vouchedBy: String?) throws {
    for device in devices {
      let held = try DeviceRecord.fetchOne(
        db, sql: "SELECT * FROM devices WHERE device_did = :did",
        arguments: ["did": device.deviceDid])
      var row = device
      let sameRoot = held?.rootDid == device.rootDid
      row.provisional =
        device.deviceDid != vouchedBy && (sameRoot ? held?.provisional ?? true : true)
      try row.insert(db, onConflict: .replace)
    }
  }

  private static func dropAndPin(
    _ db: Database, removed: [String], devices: [DeviceRecord], ourDid: String
  ) throws {
    for did in removed {
      try db.execute(sql: "DELETE FROM ratchet_sessions WHERE peer_did = ?", arguments: [did])
      try db.execute(sql: "DELETE FROM ratchet_peers WHERE peer_did = ?", arguments: [did])
    }
    for device in devices {
      var peer =
        try RatchetPeerRecord.fetchOne(
          db, sql: "SELECT * FROM ratchet_peers WHERE our_did = ? AND peer_did = ?",
          arguments: [ourDid, device.deviceDid])
        ?? RatchetPeerRecord(
          ourDid: ourDid, peerDid: device.deviceDid, peerIk: nil, lastInitTime: 0, initSentAt: 0)
      peer.peerIk = device.ik
      try peer.insert(db, onConflict: .replace)
    }
  }

  /// Starts a new list generation of the root `root` for our DID `ourDid` (navia's
  /// `docs/protocol.md`, 7.6): the stored list and its version, the spare we parked with the root
  /// (with the `SPARE` row still queued for it) and the spare it parked with us are forgotten, and
  /// `list` is stored with no version floor. A device of the root that `devices` does not name is
  /// retired at `now`; one it names is kept, with the key the list pins. With no `list` the root
  /// is left with no linked device.
  ///
  /// - Returns: the devices the new generation retired, whose sessions the caller drops.
  public func startGeneration(
    root: String, ourDid: String, list: DeviceListRecord?, devices: [DeviceRecord], now: Int64
  ) async throws -> [String] {
    try await database.write { db in
      try db.execute(
        sql: "DELETE FROM device_lists WHERE root_did = :root", arguments: ["root": root])
      try db.execute(
        sql: "DELETE FROM spares_out WHERE our_did = :our AND peer_did = :root",
        arguments: ["our": ourDid, "root": root])
      try db.execute(
        sql: "DELETE FROM spares_in WHERE our_did = :our AND peer_did = :root",
        arguments: ["our": ourDid, "root": root])
      try db.execute(
        sql: "DELETE FROM message_control_outbox WHERE kind = 'SPARE' AND recipient_did = :root",
        arguments: ["root": root])
      let removed = try Self.retireUnnamed(db, root: root, devices: devices, now: now)
      if let list {
        try list.insert(db, onConflict: .replace)
        try Self.put(db, devices, vouchedBy: nil)
      }
      try Self.dropAndPin(db, removed: removed, devices: devices, ourDid: ourDid)
      return removed
    }
  }

  // MARK: - Devices

  /// `DeviceSeatFacts` of our DID `ourDid`, the current ones first, then after any of them changed.
  public func observeSeats(ourDid: String) -> AsyncThrowingStream<DeviceSeatFacts, any Error> {
    database.observe { db in
      let devices = try String.fetchAll(
        db,
        sql: """
          SELECT root_did || ' ' || device_did || ' ' || IFNULL(retired_at, '') FROM devices \
          UNION ALL SELECT root_did || ' ' || version FROM device_lists ORDER BY 1
          """)
      let peers = try Row.fetchAll(
        db,
        sql: """
          SELECT peer_did, peer_ik FROM ratchet_peers WHERE our_did = ? AND peer_ik IS NOT NULL
          """,
        arguments: [ourDid])
      return DeviceSeatFacts(
        devices: devices,
        peerKeys: Dictionary(
          peers.map { ($0["peer_did"] as String, $0["peer_ik"] as Data) },
          uniquingKeysWith: { first, _ in first }))
    }
  }

  /// The devices the root's list names and has not retired, oldest first.
  public func devices(root: String) async throws -> [DeviceRecord] {
    try await database.read { db in
      try DeviceRecord.fetchAll(
        db,
        sql: """
          SELECT * FROM devices WHERE root_did = :root AND retired_at IS NULL ORDER BY rowid
          """,
        arguments: ["root": root])
    }
  }

  /// The devices each of `roots` has and has not retired, oldest first, one query for all of them.
  public func devices(roots: [String]) async throws -> [DeviceRecord] {
    if roots.isEmpty { return [] }
    return try await database.read { db in
      try DeviceRecord.fetchAll(
        db,
        sql: """
          SELECT * FROM devices WHERE root_did IN (\(roots.map { _ in "?" }.joined(separator: ","))) \
          AND retired_at IS NULL AND this_device = 0 ORDER BY rowid
          """,
        arguments: StatementArguments(roots))
    }
  }

  /// Whether a device other than this one was ever listed under `root`, retired ones included.
  public func hadDevices(root: String) async throws -> Bool {
    try await database.read { db in
      try Bool.fetchOne(
        db,
        sql: "SELECT EXISTS (SELECT 1 FROM devices WHERE root_did = ? AND this_device = 0)",
        arguments: [root]) ?? false
    }
  }

  /// The row of `did`, retired or not.
  public func device(_ did: String) async throws -> DeviceRecord? {
    try await database.read { db in
      try DeviceRecord.fetchOne(
        db, sql: "SELECT * FROM devices WHERE device_did = :did", arguments: ["did": did])
    }
  }

  /// This device's own DID under `root`, when `root` is one of ours and this device is a linked one.
  public func thisDevice(root: String) async throws -> String? {
    try await database.read { db in
      try String.fetchOne(
        db,
        sql: """
          SELECT device_did FROM devices WHERE root_did = :root AND this_device = 1 \
          AND retired_at IS NULL
          """,
        arguments: ["root": root])
    }
  }

  /// Marks `did` as this device's own under `root` (a linked device stores it from the snapshot
  /// and its own minting).
  /// `rows` tell the main device of `device`. `conversation` is the chat it was made for: a chat
  /// that has its DID is no new one any more.
  public func putThisDevice(
    _ device: DeviceRecord, telling rows: [SyncOutboxRecord] = [],
    madeFor conversation: String? = nil
  ) async throws {
    try await database.write { db in
      try device.insert(db, onConflict: .replace)
      for var row in rows { try row.insert(db) }
      if let conversation {
        try db.execute(
          sql: "DELETE FROM sync_revs WHERE key = ?",
          arguments: [Self.newChatPrefix + conversation])
      }
    }
  }

  /// Drops the marks of the chats that are gone, and those of the asks whose DID is.
  public func pruneNewChats() async throws {
    try await database.write { db in
      for prefix in [Self.newChatPrefix, Self.setupSeenPrefix, Self.setupOfferedPrefix] {
        try db.execute(
          sql: """
            DELETE FROM sync_revs WHERE substr(key, 1, length(:prefix)) = :prefix \
            AND substr(key, length(:prefix) + 1) NOT IN (SELECT id FROM conversations)
            """, arguments: ["prefix": prefix])
      }
      try db.execute(
        sql: """
          DELETE FROM sync_revs WHERE substr(key, 1, length(:prefix)) = :prefix \
          AND substr(key, length(:prefix) + 1) NOT IN (SELECT device_did FROM devices)
          """, arguments: ["prefix": Self.setupAskedPrefix])
    }
  }

  /// Drops the times kept for the ring keys of the groups that are gone.
  public func pruneRingKeyTimes() async throws {
    try await database.write { db in
      for prefix in [GroupRingKeyStore.raiseDuePrefix, GroupRingKeyStore.raiseWaitPrefix] {
        try db.execute(
          sql: """
            DELETE FROM sync_revs WHERE key LIKE :prefix || '%' \
            AND substr(key, length(:prefix) + 1) NOT IN (SELECT id FROM conversations)
            """, arguments: ["prefix": prefix])
      }
    }
  }

  // MARK: - Moved roots

  /// The `sync_revs` key prefix of a root that moved: `moved-root:<old> <new>`. The main device
  /// keeps it, so a report of a device DID made under the old root is taken under the new one. It
  /// stays on this device.
  public static let movedRootPrefix = "moved-root:"

  /// Drops the notes of the chats that are gone: a note stays while a chat or a group speaks from
  /// the root it leads to, or a note that stays leads on from there.
  public func pruneMovedRoots() async throws {
    try await database.write { db in
      try db.execute(
        sql: """
          WITH RECURSIVE pairs(key, rest) AS (
            SELECT key, substr(key, length(:prefix) + 1) FROM sync_revs \
            WHERE substr(key, 1, length(:prefix)) = :prefix
          ), notes(key, old, new) AS (
            SELECT key, substr(rest, 1, instr(rest, ' ') - 1), substr(rest, instr(rest, ' ') + 1) \
            FROM pairs
          ), live(key, old) AS (
            SELECT key, old FROM notes \
            WHERE EXISTS (SELECT 1 FROM conversations WHERE instr(participants, '"' || new || '"') > 0) \
            OR EXISTS (SELECT 1 FROM group_members WHERE is_self = 1 AND group_did = new)
            UNION
            SELECT notes.key, notes.old FROM notes JOIN live ON notes.new = live.old
          )
          DELETE FROM sync_revs WHERE key IN (SELECT key FROM notes) \
          AND key NOT IN (SELECT key FROM live)
          """, arguments: ["prefix": Self.movedRootPrefix])
    }
  }

  public func noteMovedRoot(from old: String, to new: String) async throws {
    try await database.write { db in
      // One note a root: an earlier move from it, one the other side never answered, is void
      try db.execute(
        sql: "DELETE FROM sync_revs WHERE substr(key, 1, length(:prefix)) = :prefix",
        arguments: ["prefix": "\(Self.movedRootPrefix)\(old) "])
      try db.execute(
        sql: "INSERT INTO sync_revs (key, rev) VALUES (?, 1)",
        arguments: ["\(Self.movedRootPrefix)\(old) \(new)"])
    }
  }

  /// The root `old` moved to, as noted; nil when none is.
  public func movedRoot(from old: String) async throws -> String? {
    try await database.read { db in
      try String.fetchOne(
        db,
        sql: """
          SELECT substr(key, length(:prefix) + 1) FROM sync_revs \
          WHERE substr(key, 1, length(:prefix)) = :prefix LIMIT 1
          """,
        arguments: ["prefix": "\(Self.movedRootPrefix)\(old) "])
    }
  }

  // MARK: - New chats

  /// The `sync_revs` key prefix of a chat filed from a `contact` item, one made after the link. It
  /// stays on this device. At Maximum only such a chat gets a mailbox by itself.
  public static let newChatPrefix = "new-chat:"

  /// The ids of the chats that came after the link.
  public func newChats() async throws -> Set<String> {
    try await database.read { db in
      try Set(
        String.fetchAll(
          db,
          sql: """
            SELECT id FROM conversations WHERE '\(Self.newChatPrefix)' || id IN \
            (SELECT key FROM sync_revs)
            """))
    }
  }

  /// The chat `conversation` while it does not work on this linked device, the current answer first,
  /// then after any change. Nil on the main device and for a chat nobody writes to.
  public func observeChatWithoutDevice(conversation: String)
    -> AsyncThrowingStream<ChatWithoutDevice?, any Error>
  {
    database.observe { db in try Self.withoutDevice(conversation: conversation, db) }
  }

  /// Every chat `observeChatWithoutDevice` answers for, by its id, the current ones first, then
  /// after any change.
  public func observeChatsWithoutDevice()
    -> AsyncThrowingStream<[String: ChatWithoutDevice], any Error>
  {
    database.observe { db in
      guard try Self.isLinkedDevice(db) else { return [:] }
      let chats = try ConversationRecord.fetchAll(
        db, sql: "SELECT * FROM conversations WHERE status = ?",
        arguments: [ConversationStatus.active.rawValue])
      return try chats.reduce(into: [:]) { found, chat in
        found[chat.id] = try Self.withoutDevice(chat, db)
      }
    }
  }

  /// The facts a call is offered by, the current ones first, then after any change. Empty on the
  /// main device.
  public func observeCallChats() -> AsyncThrowingStream<CallChats, any Error> {
    database.observe { db in
      guard try Self.isLinkedDevice(db) else {
        return CallChats(missing: [:], ownDids: [:], mainLevel: nil)
      }
      let chats = try ConversationRecord.fetchAll(
        db, sql: "SELECT * FROM conversations WHERE status = ?",
        arguments: [ConversationStatus.active.rawValue])
      var missing: [String: ChatWithoutDevice] = [:]
      var ownDids: [String: String] = [:]
      for chat in chats {
        missing[chat.id] = try Self.withoutDevice(chat, db)
        if let root = try Self.ourRoot(of: chat, db) {
          ownDids[chat.id] = try Self.ownDid(under: root, db)
        }
      }
      return CallChats(missing: missing, ownDids: ownDids, mainLevel: try Self.mainLevel(db))
    }
  }

  /// What `observeChatWithoutDevice` answers for `conversation` now.
  public func chatWithoutDevice(conversation: String) async throws -> ChatWithoutDevice? {
    try await database.read { db in try Self.withoutDevice(conversation: conversation, db) }
  }

  private static func withoutDevice(conversation: String, _ db: Database) throws
    -> ChatWithoutDevice?
  {
    guard try isLinkedDevice(db),
      let chat = try ConversationRecord.fetchOne(db, key: conversation)
    else { return nil }
    return try withoutDevice(chat, db)
  }

  private static func withoutDevice(_ chat: ConversationRecord, _ db: Database) throws
    -> ChatWithoutDevice?
  {
    guard let missing = try standing(of: chat, db) else { return nil }
    switch missing {
    case .unnamed(let own):
      return ChatWithoutDevice(queued: true, unnamed: own, askedAt: try askedAt(own, db))
    case .held(let own):
      return ChatWithoutDevice(queued: true, askedAt: try askedAt(own, db))
    case .did:
      let marked =
        try Bool.fetchOne(
          db, sql: "SELECT EXISTS (SELECT 1 FROM sync_revs WHERE key = ?)",
          arguments: [newChatPrefix + chat.id]) == true
      // A hidden direct chat is in no queue (`OwnRoots`)
      return ChatWithoutDevice(
        queued: marked && !(chat.isHidden && chat.type == ConversationType.direct.rawValue))
    }
  }

  private static func isLinkedDevice(_ db: Database) throws -> Bool {
    try Bool.fetchOne(db, sql: "SELECT EXISTS (SELECT 1 FROM own_devices WHERE main = 1)") == true
  }

  private enum Missing {
    /// No DID of this device under the root.
    case did
    /// One the main device's list does not name yet: the other side does not know it.
    case unnamed(String)
    /// One the list names, which nothing is written from yet (`firstWritePrefix`).
    case held(String)
  }

  private static func askedAt(_ did: String, _ db: Database) throws -> Int64? {
    try Int64.fetchOne(
      db, sql: "SELECT rev FROM sync_revs WHERE key = ?", arguments: [setupAskedPrefix + did])
  }

  /// Our root in `chat`; nil where nobody is written to.
  private static func ourRoot(of chat: ConversationRecord, _ db: Database) throws -> String? {
    switch chat.type {
    case ConversationType.group.rawValue:
      return try String.fetchOne(
        db,
        sql: """
          SELECT group_did FROM group_members WHERE group_id = ? AND is_self = 1 \
          AND left_at IS NULL
          """,
        arguments: [chat.id])
    case ConversationType.direct.rawValue:
      let participants = ConversationMapper.toDomainModel(chat).participants
      // The note to self has no other side and no mailbox
      return participants.contains { !$0.isCurrentUser }
        ? participants.first(where: \.isCurrentUser)?.userId : nil
    default:
      return nil
    }
  }

  /// The DID this device uses under `root`.
  private static func ownDid(under root: String, _ db: Database) throws -> String? {
    try String.fetchOne(
      db,
      sql: """
        SELECT device_did FROM devices WHERE root_did = ? AND this_device = 1 \
        AND retired_at IS NULL
        """,
      arguments: [root])
  }

  /// What a chat somebody writes to still lacks on this device; nil when it works.
  private static func standing(of chat: ConversationRecord, _ db: Database) throws -> Missing? {
    guard chat.status == ConversationStatus.active.rawValue,
      let root = try ourRoot(of: chat, db)
    else { return nil }
    guard let own = try ownDid(under: root, db) else { return .did }
    let list = try DeviceListRecord.fetchOne(
      db, sql: "SELECT * FROM device_lists WHERE root_did = ? AND own = 1", arguments: [root])
    let named = list.map { DeviceListBlob.devices(of: $0.blob) } ?? []
    guard named.contains(where: { $0.utf8.elementsEqual(own.utf8) }) else { return .unnamed(own) }
    let held = try Bool.fetchOne(
      db, sql: "SELECT EXISTS (SELECT 1 FROM sync_revs WHERE key = ? AND rev >= 0)",
      arguments: [firstWritePrefix + own])
    return held == true ? .held(own) : nil
  }

  // MARK: - A chat the person asks for

  /// The `sync_revs` key prefix of an ask, `setup-asked:<DID>`, holding when it was made. The marks
  /// of asks stay on this device.
  private static let setupAskedPrefix = "setup-asked:"
  /// `setup-seen:<conversation id>`: the word on a chat not set up that only explains was closed
  /// in that chat; `setup-offered:`, the one that offers to set it up.
  private static let setupSeenPrefix = "setup-seen:"
  private static let setupOfferedPrefix = "setup-offered:"
  /// Set on a linked device once its main one has said that it keeps reports (`holds_unmoved`).
  private static let mainHoldsKey = "main-holds-unmoved"

  public func noteSetupAsked(_ did: String, at: Int64) async throws {
    try await database.write { db in
      try db.execute(
        sql: "INSERT OR REPLACE INTO sync_revs (key, rev) VALUES (?, ?)",
        arguments: [Self.setupAskedPrefix + did, at])
    }
  }

  public func isSetupAsked(_ did: String) async throws -> Bool {
    try await database.read { db in try Self.askedAt(did, db) != nil }
  }

  public func noteSetupShown(_ conversationId: String, offer: Bool) async throws {
    try await mark([Self.shownPrefix(offer: offer) + conversationId])
  }

  public func isSetupShown(_ conversationId: String, offer: Bool) async throws -> Bool {
    try await isMarked(Self.shownPrefix(offer: offer) + conversationId)
  }

  private static func shownPrefix(offer: Bool) -> String {
    offer ? setupOfferedPrefix : setupSeenPrefix
  }

  public func noteMainHoldsUnmoved() async throws {
    try await mark([Self.mainHoldsKey])
  }

  public func mainHoldsUnmoved() async throws -> Bool {
    try await isMarked(Self.mainHoldsKey)
  }

  private func isMarked(_ key: String) async throws -> Bool {
    try await database.read { db in
      try Bool.fetchOne(
        db, sql: "SELECT EXISTS (SELECT 1 FROM sync_revs WHERE key = ?)", arguments: [key]) ?? false
    }
  }

  /// The DIDs asked for whose wait has no hours and that no link-up has written from, the current
  /// ones first, then after any change: each is owed its link at once.
  public func observeAskedFirstWrites() -> AsyncThrowingStream<Set<String>, any Error> {
    database.observe { db in
      try Set(
        String.fetchAll(
          db,
          sql: """
            SELECT substr(key, length(:wait) + 1) FROM sync_revs \
            WHERE substr(key, 1, length(:wait)) = :wait AND rev = 0 \
            AND (:asked || substr(key, length(:wait) + 1)) IN (SELECT key FROM sync_revs)
            """,
          arguments: ["wait": Self.firstWritePrefix, "asked": Self.setupAskedPrefix]))
    }
  }

  /// The mailboxes of chats that no device row names: one registered for an ask that was cut
  /// short. A rotation and a move back have rows of their own shape and are left out.
  public func unnamedChatMailboxes() async throws -> [String] {
    try await database.read { db in
      try String.fetchAll(
        db,
        sql: """
          SELECT did FROM mailboxes WHERE conversation IS NOT NULL AND state != :closed \
          AND replaces IS NULL AND moves_to IS NULL \
          AND did NOT IN (SELECT device_did FROM devices)
          """,
        arguments: ["closed": MailboxState.closed.rawValue])
    }
  }

  /// Whether the main device's list of `root` names the DID this device has there.
  public func isNamedHere(root: String) async throws -> Bool {
    try await database.read { db in
      guard let own = try Self.thisDevice(root: root, db),
        let list = try Self.ownList(root: root, db)
      else { return false }
      return Self.names(list.blob, own)
    }
  }

  /// Drops the DID this device has under `root` when the held list of it names that DID and `blob`,
  /// a newer one, does not: the chat moved on without this device. Returns the DID dropped.
  public func forgetDroppedDid(root: String, version: Int64, blob: Data) async throws -> String? {
    try await database.write { db in
      guard let own = try Self.thisDevice(root: root, db),
        let held = try Self.ownList(root: root, db), version > held.version,
        Self.names(held.blob, own), !Self.names(blob, own)
      else { return nil }
      try Self.forget(ownDid: own, db)
      return own
    }
  }

  /// Drops the DID `did` of this device, with what was kept of an ask for it.
  public func forgetThisDevice(_ did: String) async throws {
    try await database.write { db in try Self.forget(ownDid: did, db) }
  }

  private static func forget(ownDid did: String, _ db: Database) throws {
    try db.execute(sql: "DELETE FROM devices WHERE device_did = ?", arguments: [did])
    try db.execute(
      sql: "DELETE FROM sync_revs WHERE key IN (?, ?)",
      arguments: [setupAskedPrefix + did, firstWritePrefix + did])
  }

  private static func thisDevice(root: String, _ db: Database) throws -> String? {
    try String.fetchOne(
      db,
      sql: """
        SELECT device_did FROM devices WHERE root_did = ? AND this_device = 1 \
        AND retired_at IS NULL
        """,
      arguments: [root])
  }

  private static func ownList(root: String, _ db: Database) throws -> DeviceListRecord? {
    try DeviceListRecord.fetchOne(
      db, sql: "SELECT * FROM device_lists WHERE root_did = ? AND own = 1", arguments: [root])
  }

  private static func names(_ blob: Data, _ did: String) -> Bool {
    DeviceListBlob.devices(of: blob).contains { $0.utf8.elementsEqual(did.utf8) }
  }

  // MARK: - Reports held until a chat has moved

  /// The `sync_revs` key prefix of a report the main device keeps until the chat of its root is on
  /// a mailbox: `held-keys:<root>\n<own device id>\n<the item>`.
  private static let heldKeysPrefix = "held-keys:"

  public func holdKeys(root: String, ownDeviceId: String, item: String) async throws {
    try await mark(["\(Self.heldKeysPrefix)\(root)\n\(ownDeviceId)\n\(item)"])
  }

  /// What is held, each as `holdKeys` took it.
  public func heldKeys() async throws -> [(root: String, ownDeviceId: String, item: String)] {
    try await marked(Self.heldKeysPrefix).sorted().compactMap { held in
      let parts = held.split(separator: "\n", maxSplits: 2, omittingEmptySubsequences: false)
      guard parts.count == 3 else { return nil }
      return (String(parts[0]), String(parts[1]), String(parts[2]))
    }
  }

  public func dropHeldKeys(root: String, ownDeviceId: String, item: String) async throws {
    try await database.write { db in
      try db.execute(
        sql: "DELETE FROM sync_revs WHERE key = ?",
        arguments: ["\(Self.heldKeysPrefix)\(root)\n\(ownDeviceId)\n\(item)"])
    }
  }

  // MARK: - First writes of new mailboxes

  /// The `sync_revs` key prefix of a mailbox of this linked device that is not written from yet:
  /// `first-write:<DID>`, holding when it may be, or 0 once that time is over and the session with
  /// our root is still to be asked for. It stays on this device.
  public static let firstWritePrefix = "first-write:"
  /// What is kept once a link-up may write from the mailbox: nothing holds it any more, and the
  /// session with our root may still be to ask for.
  public static let firstWriteOpen: Int64 = -1

  /// The time kept for `did`; nil when nothing is kept.
  public func firstWrite(_ did: String) async throws -> Int64? {
    try await database.read { db in
      try Int64.fetchOne(
        db, sql: "SELECT rev FROM sync_revs WHERE key = ?",
        arguments: [Self.firstWritePrefix + did])
    }
  }

  /// Keeps `until` for `did`, unless a time is kept for it already.
  public func holdFirstWrite(_ did: String, until: Int64) async throws {
    try await database.write { db in
      try db.execute(
        sql: "INSERT OR IGNORE INTO sync_revs (key, rev) VALUES (?, ?)",
        arguments: [Self.firstWritePrefix + did, until])
    }
  }

  /// The hours of `did` are over; no link-up that may write first has come yet.
  public func endFirstWriteWait(_ did: String) async throws {
    try await setFirstWrite(did, 0)
  }

  /// A link-up that may write first came for `did`.
  public func openFirstWrite(_ did: String) async throws {
    try await setFirstWrite(did, Self.firstWriteOpen)
  }

  private func setFirstWrite(_ did: String, _ value: Int64) async throws {
    try await database.write { db in
      try db.execute(
        sql: "UPDATE sync_revs SET rev = ? WHERE key = ?",
        arguments: [value, Self.firstWritePrefix + did])
    }
  }

  public func dropFirstWrite(_ did: String) async throws {
    try await database.write { db in
      try db.execute(
        sql: "DELETE FROM sync_revs WHERE key = ?", arguments: [Self.firstWritePrefix + did])
    }
  }

  public func firstWrites() async throws -> [(did: String, until: Int64)] {
    try await database.read { db in
      try Row.fetchAll(
        db,
        sql: """
          SELECT substr(key, length(:prefix) + 1) AS did, rev FROM sync_revs \
          WHERE substr(key, 1, length(:prefix)) = :prefix
          """,
        arguments: ["prefix": Self.firstWritePrefix]
      ).map { (did: $0["did"], until: $0["rev"]) }
    }
  }

  // MARK: - Spares

  public func spareIn(peerDid: String, ourDid: String) async throws -> SpareInRecord? {
    try await database.read { db in
      try SpareInRecord.fetchOne(
        db,
        sql: "SELECT * FROM spares_in WHERE peer_did = :peer AND our_did = :our",
        arguments: ["peer": peerDid, "our": ourDid])
    }
  }

  /// Keeps `spare` instead of the one the same pair held.
  public func putSpareIn(_ spare: SpareInRecord) async throws {
    try await database.write { db in try spare.insert(db, onConflict: .replace) }
  }

  /// The spare `peerDid` parked with `ourDid`, removed as it is read: a one-time key is spent once.
  public func takeSpareIn(peerDid: String, ourDid: String) async throws -> SpareInRecord? {
    try await database.write { db in
      guard
        let spare = try SpareInRecord.fetchOne(
          db, sql: "SELECT * FROM spares_in WHERE peer_did = :peer AND our_did = :our",
          arguments: ["peer": peerDid, "our": ourDid])
      else { return nil }
      try db.execute(
        sql: "DELETE FROM spares_in WHERE peer_did = :peer AND our_did = :our",
        arguments: ["peer": peerDid, "our": ourDid])
      return spare
    }
  }

  public func spareOut(ourDid: String, peerDid: String) async throws -> SpareOutRecord? {
    try await database.read { db in
      try SpareOutRecord.fetchOne(
        db,
        sql: "SELECT * FROM spares_out WHERE our_did = :our AND peer_did = :peer",
        arguments: ["our": ourDid, "peer": peerDid])
    }
  }

  public func putSpareOut(_ spare: SpareOutRecord) async throws {
    try await database.write { db in try spare.insert(db, onConflict: .replace) }
  }

  /// Marks the spare of the pair used up at `now`. False when none is parked or it already is.
  public func consumeSpareOut(ourDid: String, peerDid: String, now: Int64) async throws -> Bool {
    try await database.write { db in
      try db.execute(
        sql: """
          UPDATE spares_out SET consumed_at = :now WHERE our_did = :our AND peer_did = :peer \
          AND consumed_at IS NULL
          """,
        arguments: ["now": now, "our": ourDid, "peer": peerDid])
      return db.changesCount > 0
    }
  }

  // MARK: - Own devices

  public func ownDevices() async throws -> [OwnDeviceRecord] {
    try await database.read { db in
      try OwnDeviceRecord.fetchAll(db, sql: "SELECT * FROM own_devices ORDER BY rowid")
    }
  }

  public func putOwnDevice(_ device: OwnDeviceRecord) async throws {
    try await database.write { db in try device.insert(db, onConflict: .replace) }
  }

  /// Names the pending device `id`; false when it is gone or already named, so a device a cancel
  /// just dropped is never brought back.
  public func nameOwnDevice(id: String, name: String, platform: String) async throws -> Bool {
    try await database.write { db in
      try db.execute(
        sql: "UPDATE own_devices SET name = ?, platform = ? WHERE id = ? AND name = ''",
        arguments: [name, platform, id])
      return db.changesCount > 0
    }
  }

  // MARK: - Ring tokens

  /// Keeps the token the main device gave for ringing `callee`.
  public func putRingToken(callee: String, token: Data) async throws {
    try await database.write { db in
      try db.execute(
        sql: "INSERT OR REPLACE INTO ring_tokens (callee, token) VALUES (?, ?)",
        arguments: [callee, token])
    }
  }

  public func ringToken(callee: String) async throws -> Data? {
    try await database.read { db in
      try Data.fetchOne(
        db, sql: "SELECT token FROM ring_tokens WHERE callee = ?", arguments: [callee])
    }
  }

  /// The DIDs among `callees` the main device has not yet given to the linked device `deviceId`.
  public func ringNotGiven(deviceId: String, among callees: [String]) async throws -> [String] {
    try await database.read { db in
      let given = Set(
        try String.fetchAll(
          db, sql: "SELECT callee FROM ring_given WHERE device_id = ?", arguments: [deviceId]))
      return callees.filter { !given.contains($0) }
    }
  }

  public func markRingGiven(deviceId: String, callees: [String]) async throws {
    try await database.write { db in
      for callee in callees {
        try db.execute(
          sql: "INSERT OR IGNORE INTO ring_given (device_id, callee) VALUES (?, ?)",
          arguments: [deviceId, callee])
      }
    }
  }

  // MARK: - Ring tokens given again

  private static let ringsAgainPrefix = "rings-again:"

  /// Whether the linked device `deviceId` was given its ring tokens once more, on being heard to
  /// run an app that keeps them.
  public func gaveRingsAgain(deviceId: String) async throws -> Bool {
    try await database.read { db in
      try Bool.fetchOne(
        db, sql: "SELECT 1 FROM sync_revs WHERE key = ?",
        arguments: [Self.ringsAgainPrefix + deviceId]) ?? false
    }
  }

  public func noteRingsAgain(deviceId: String) async throws {
    try await database.write { db in
      try db.execute(
        sql: "INSERT OR REPLACE INTO sync_revs (key, rev) VALUES (?, 1)",
        arguments: [Self.ringsAgainPrefix + deviceId])
    }
  }

  /// The linked devices `gaveRingsAgain` holds for.
  public func devicesGivenRingsAgain() async throws -> [String] {
    try await database.read { db in
      try String.fetchAll(
        db,
        sql: """
          SELECT substr(key, length(:prefix) + 1) FROM sync_revs \
          WHERE substr(key, 1, length(:prefix)) = :prefix
          """,
        arguments: ["prefix": Self.ringsAgainPrefix])
    }
  }

  /// Drops every such mark, so that each device is given its tokens again when next heard.
  public func forgetRingsAgain() async throws {
    try await database.write { db in
      try db.execute(
        sql: "DELETE FROM sync_revs WHERE substr(key, 1, length(:prefix)) = :prefix",
        arguments: ["prefix": Self.ringsAgainPrefix])
    }
  }

  /// Forgets that the tokens of `callees`, of every callee when nil, were given to `deviceIds`.
  public func forgetRingGiven(deviceIds: [String], callees: [String]? = nil) async throws {
    try await database.write { db in
      for deviceId in deviceIds {
        guard let callees else {
          try db.execute(sql: "DELETE FROM ring_given WHERE device_id = ?", arguments: [deviceId])
          continue
        }
        for callee in callees {
          try db.execute(
            sql: "DELETE FROM ring_given WHERE device_id = ? AND callee = ?",
            arguments: [deviceId, callee])
        }
      }
    }
  }

  // MARK: - Linking

  /// Stores `list` as it is, as the main device signed it or as a linked device received it, with
  /// no version check: the caller holds the rules.
  public func putList(_ list: DeviceListRecord) async throws {
    try await database.write { db in try list.insert(db, onConflict: .replace) }
  }

  /// The root `old` moved to the DID `new`: its list ends, and every device row of it, the retired
  /// ones too, is filed under `new`.
  public func moveRoot(from old: String, to new: String) async throws {
    try await database.write { db in
      try db.execute(
        sql: "DELETE FROM device_lists WHERE root_did = :old", arguments: ["old": old])
      try db.execute(
        sql: "UPDATE devices SET root_did = :new WHERE root_did = :old",
        arguments: ["old": old, "new": new])
    }
  }

  /// Forgets the list of `root`, the devices it named stay.
  public func deleteList(root: String) async throws {
    try await database.write { db in
      try db.execute(
        sql: "DELETE FROM device_lists WHERE root_did = :root", arguments: ["root": root])
    }
  }

  /// The devices of `root` that are not this one and are not retired.
  public func linkedDevices(of root: String) async throws -> [DeviceRecord] {
    try await database.read { db in
      try DeviceRecord.fetchAll(
        db,
        sql: """
          SELECT * FROM devices WHERE root_did = :root AND retired_at IS NULL \
          AND this_device = 0 ORDER BY rowid
          """,
        arguments: ["root": root])
    }
  }

  /// The devices not retired that the linked device `ownDeviceId` minted under our roots.
  public func devices(ownedBy ownDeviceId: String) async throws -> [DeviceRecord] {
    try await database.read { db in
      try DeviceRecord.fetchAll(
        db,
        sql: """
          SELECT * FROM devices WHERE owner_device_id = :owner AND retired_at IS NULL ORDER BY rowid
          """,
        arguments: ["owner": ownDeviceId])
    }
  }

  /// `devices(ownedBy:)` with the retired rows.
  public func everyDevice(ownedBy ownDeviceId: String) async throws -> [DeviceRecord] {
    try await database.read { db in
      try DeviceRecord.fetchAll(
        db, sql: "SELECT * FROM devices WHERE owner_device_id = :owner ORDER BY rowid",
        arguments: ["owner": ownDeviceId])
    }
  }

  // MARK: - Devices linked below Maximum

  /// The `sync_revs` key prefixes of what the person answered about a linked device: to unlink it
  /// (not done yet), or to keep it. Both go with the device.
  private static let relinkOwedPrefix = "relink-owed:"
  private static let relinkKeptPrefix = "relink-kept:"

  public func relinkOwed() async throws -> Set<String> {
    try await marked(Self.relinkOwedPrefix)
  }

  public func relinkKept() async throws -> Set<String> {
    try await marked(Self.relinkKeptPrefix)
  }

  public func oweRelink(_ ids: [String]) async throws {
    try await mark(ids.map { Self.relinkOwedPrefix + $0 })
  }

  public func keepRelink(_ ids: [String]) async throws {
    try await mark(ids.map { Self.relinkKeptPrefix + $0 })
  }

  /// Forgets the yes to unlink one device.
  public func settleRelink(id: String) async throws {
    try await database.write { db in
      try db.execute(
        sql: "DELETE FROM sync_revs WHERE key = ?", arguments: [Self.relinkOwedPrefix + id])
    }
  }

  /// Drops what was answered about a device that is linked no longer.
  public func dropRelinkOrphans() async throws {
    try await database.write { db in
      for prefix in [Self.relinkOwedPrefix, Self.relinkKeptPrefix] {
        try db.execute(
          sql: """
            DELETE FROM sync_revs WHERE substr(key, 1, length(:prefix)) = :prefix \
            AND substr(key, length(:prefix) + 1) NOT IN (SELECT id FROM own_devices WHERE main = 0)
            """,
          arguments: ["prefix": prefix])
      }
    }
  }

  public func dropRelinkOwed() async throws {
    try await database.write { db in
      try db.execute(
        sql: "DELETE FROM sync_revs WHERE substr(key, 1, length(:prefix)) = :prefix",
        arguments: ["prefix": Self.relinkOwedPrefix])
    }
  }

  private func mark(_ keys: [String]) async throws {
    try await database.write { db in
      for key in keys {
        try db.execute(
          sql: "INSERT OR REPLACE INTO sync_revs (key, rev) VALUES (?, 1)", arguments: [key])
      }
    }
  }

  private func marked(_ prefix: String) async throws -> Set<String> {
    try await database.read { db in
      try Set(
        String.fetchAll(
          db,
          sql: """
            SELECT substr(key, length(:prefix) + 1) FROM sync_revs \
            WHERE substr(key, 1, length(:prefix)) = :prefix
            """,
          arguments: ["prefix": prefix]))
    }
  }

  // MARK: - The list of a root that moved

  /// The `sync_revs` key prefix of a new root whose move is stored and whose list is not settled.
  private static let unsettledPrefix = "list-unsettled:"

  public func noteUnsettled(root: String) async throws {
    try await mark([Self.unsettledPrefix + root])
  }

  public func unsettledRoots() async throws -> Set<String> {
    try await marked(Self.unsettledPrefix)
  }

  public func forgetUnsettled(root: String) async throws {
    try await database.write { db in
      try db.execute(
        sql: "DELETE FROM sync_revs WHERE key = ?", arguments: [Self.unsettledPrefix + root])
    }
  }

  // MARK: - A list signed a second time

  /// The `sync_revs` key prefix of a new root whose list of a move was signed again: the contacts
  /// are owed it, though it may name what was named before.
  private static let resignedPrefix = "list-resigned:"

  public func noteResigned(root: String) async throws {
    try await mark([Self.resignedPrefix + root])
  }

  public func isResigned(root: String) async throws -> Bool {
    try await database.read { db in
      try Bool.fetchOne(
        db, sql: "SELECT EXISTS (SELECT 1 FROM sync_revs WHERE key = ?)",
        arguments: [Self.resignedPrefix + root]) ?? false
    }
  }

  public func forgetResigned(root: String) async throws {
    try await database.write { db in
      try db.execute(
        sql: "DELETE FROM sync_revs WHERE key = ?", arguments: [Self.resignedPrefix + root])
    }
  }

  /// Whether the linked device `ownDeviceId` is in the list we signed for our DID in the group
  /// `groupId`.
  public func isListed(_ ownDeviceId: String, inGroup groupId: String) async throws -> Bool {
    try await database.read { db in
      try Bool.fetchOne(
        db,
        sql: """
          SELECT EXISTS(
            SELECT 1 FROM devices INNER JOIN group_members ON group_members.group_did = devices.root_did
            WHERE devices.owner_device_id = :owner AND devices.retired_at IS NULL
              AND group_members.group_id = :groupId AND group_members.is_self = 1
          )
          """,
        arguments: ["owner": ownDeviceId, "groupId": groupId]) ?? false
    }
  }

  /// The DIDs this device uses itself under our roots, each with its root.
  public func thisDevices() async throws -> [DeviceRecord] {
    try await database.read { db in
      try DeviceRecord.fetchAll(
        db, sql: "SELECT * FROM devices WHERE this_device = 1 AND retired_at IS NULL")
    }
  }

  /// Retires `did` at `now`, so no frame of it is taken again and no list brings it back.
  public func retire(_ did: String, now: Int64) async throws {
    try await database.write { db in
      try db.execute(
        sql: "UPDATE devices SET retired_at = :now WHERE device_did = :did AND retired_at IS NULL",
        arguments: ["now": now, "did": did])
    }
  }

  /// Whether `did` is in use as a conversation DID of ours on this device, as a root or as a device
  /// DID.
  public func isDeviceDid(_ did: String) async throws -> Bool {
    try await database.read { db in
      try Bool.fetchOne(
        db, sql: "SELECT EXISTS (SELECT 1 FROM devices WHERE device_did = :did)",
        arguments: ["did": did]) ?? false
    }
  }

  public func ownDevice(id: String) async throws -> OwnDeviceRecord? {
    try await database.read { db in
      try OwnDeviceRecord.fetchOne(
        db, sql: "SELECT * FROM own_devices WHERE id = :id", arguments: ["id": id])
    }
  }

  private static let codePrefix = "link-code:"

  /// Notes that the code of the pending pair `id` was shown at `now`.
  public func markCodeShown(id: String, at now: Int64) async throws {
    try await database.write { db in
      try db.execute(
        sql: "INSERT OR REPLACE INTO sync_revs (key, rev) VALUES (?, ?)",
        arguments: [Self.codePrefix + id, now])
    }
  }

  /// Ends the pairs whose code was shown more than `validity` milliseconds before `now`, and the
  /// ones with no note of it: a pair that has no other end yet answers nobody after that.
  public func expireCodes(now: Int64, validity: Int64) async throws {
    let waiting = try await database.read { db in
      try Bool.fetchOne(
        db, sql: "SELECT EXISTS (SELECT 1 FROM own_devices WHERE link_peer_did = '')") ?? false
    }
    if !waiting { return }
    try await database.write { db in
      try db.execute(
        sql: """
          DELETE FROM own_devices WHERE link_peer_did = '' AND NOT EXISTS (SELECT 1 FROM sync_revs \
          WHERE key = ? || own_devices.id AND rev > ?)
          """,
        arguments: [Self.codePrefix, now - validity])
      try db.execute(
        sql: """
          DELETE FROM sync_revs WHERE key LIKE '\(Self.codePrefix)%' AND rev <= ?
          """,
        arguments: [now - validity])
    }
  }

  /// The device whose link DID is `peerLinkDid`.
  public func ownDevice(peerLinkDid: String) async throws -> OwnDeviceRecord? {
    try await database.read { db in
      try OwnDeviceRecord.fetchOne(
        db, sql: "SELECT * FROM own_devices WHERE link_peer_did = :did",
        arguments: ["did": peerLinkDid])
    }
  }

  /// The pair that was made for a link code of ours and whose other end has not answered yet: our
  /// link DID and none of its.
  public func pendingJoin(ourLinkDid: String) async throws -> OwnDeviceRecord? {
    try await database.read { db in
      try OwnDeviceRecord.fetchOne(
        db, sql: "SELECT * FROM own_devices WHERE link_our_did = :did AND link_peer_did = ''",
        arguments: ["did": ourLinkDid])
    }
  }

  // MARK: - Main device's level

  // What the main device told and what was raised here, each the index of a level in
  // `PrivacyLevel.allCases` and the rev of the `settings` item that carried it. In `sync_revs`,
  // which a backup and the link snapshot never carry.
  private static let toldKeys = (level: "main-level", rev: "main-level-rev")
  private static let raisedKeys = (level: "raised-level", rev: "raised-level-rev")
  private static let sentLevelKey = "sent-level"
  private static let untakenLevelKey = "untaken-level"

  private struct LevelEntry {
    let index: Int
    let rev: Int64

    /// Nil once the main device told a level under a higher rev than this raise.
    func standing(over told: LevelEntry?) -> LevelEntry? {
      if let told, rev < told.rev { return nil }
      return self
    }
  }

  /// On a linked device, the main device's level as far as it is known here, as the index of the
  /// level in `PrivacyLevel.allCases`; nil until the main device has told one or this device was
  /// raised. It is what was told when that has the higher rev, else the higher of the two. Unlike
  /// this device's own level it comes down too.
  public func mainLevel() async throws -> Int? {
    try await database.read { db in try Self.mainLevel(db) }
  }

  private static func mainLevel(_ db: Database) throws -> Int? {
    let told = try entry(toldKeys, db)
    let raised = try entry(raisedKeys, db)?.standing(over: told)
    return [told?.index, raised?.index].compactMap { $0 }.max()
  }

  /// Keeps the level the main device told in a `settings` item of `rev`.
  ///
  /// - Returns: false, and nothing changes, when a level it told under a higher rev is held or
  ///   `rev` is more than `SyncStore.maxRevAhead` past `now`.
  @discardableResult
  public func noteMainLevel(_ index: Int, rev: Int64, now: Int64) async throws -> Bool {
    try await database.write { db in
      // A rev that is no clock's would outrank every later raise made here
      let ceiling = now + SyncStore.maxRevAhead
      if rev > ceiling { return false }
      if let told = try Self.entry(Self.toldKeys, db), rev < told.rev, told.rev <= ceiling {
        return false
      }
      try Self.keep(LevelEntry(index: index, rev: rev), Self.toldKeys, db)
      return true
    }
  }

  /// The person raised this linked device with a `settings` item of `rev`. The main device takes a
  /// raise over, so the level goes up with it until that one tells a level under a higher rev.
  public func noteRaisedLevel(_ index: Int, rev: Int64) async throws {
    try await database.write { db in
      let told = try Self.entry(Self.toldKeys, db)
      let raised = try Self.entry(Self.raisedKeys, db)
      if let raised, rev <= raised.rev { return }
      let higher = max(index, raised?.standing(over: told)?.index ?? index)
      try Self.keep(LevelEntry(index: higher, rev: rev), Self.raisedKeys, db)
    }
  }

  /// On the main device, the level it last queued for its linked devices; nil until it has.
  public func sentLevel() async throws -> Int? {
    try await database.read { db in
      try Int.fetchOne(
        db, sql: "SELECT rev FROM sync_revs WHERE key = ?", arguments: [Self.sentLevelKey])
    }
  }

  public func noteSentLevel(_ index: Int) async throws {
    try await database.write { db in
      try db.execute(
        sql: "INSERT OR REPLACE INTO sync_revs (key, rev) VALUES (?, ?)",
        arguments: [Self.sentLevelKey, index])
    }
  }

  /// On the main device, the highest level a linked device raised to that could not be taken over
  /// here; nil when there is none.
  public func untakenLevel() async throws -> Int? {
    try await database.read { db in
      try Int.fetchOne(
        db, sql: "SELECT rev FROM sync_revs WHERE key = ?", arguments: [Self.untakenLevelKey])
    }
  }

  public func noteUntakenLevel(_ index: Int) async throws {
    try await database.write { db in
      try db.execute(
        sql: """
          INSERT INTO sync_revs (key, rev) VALUES (?, ?) \
          ON CONFLICT (key) DO UPDATE SET rev = max(rev, excluded.rev)
          """,
        arguments: [Self.untakenLevelKey, index])
    }
  }

  public func forgetUntakenLevel() async throws {
    try await database.write { db in
      try db.execute(sql: "DELETE FROM sync_revs WHERE key = ?", arguments: [Self.untakenLevelKey])
    }
  }

  private static func entry(_ keys: (level: String, rev: String), _ db: Database) throws
    -> LevelEntry?
  {
    let sql = "SELECT rev FROM sync_revs WHERE key = ?"
    guard let index = try Int.fetchOne(db, sql: sql, arguments: [keys.level]),
      let rev = try Int64.fetchOne(db, sql: sql, arguments: [keys.rev])
    else { return nil }
    return LevelEntry(index: index, rev: rev)
  }

  private static func keep(
    _ entry: LevelEntry, _ keys: (level: String, rev: String), _ db: Database
  ) throws {
    try db.execute(
      sql: "INSERT OR REPLACE INTO sync_revs (key, rev) VALUES (?, ?), (?, ?)",
      arguments: [keys.rev, entry.rev, keys.level, entry.index])
  }

  // MARK: - Main device replaced

  private static let replacedPrefix = "main-replaced:"

  /// On a linked device: the main device behind the link pair (`ourLinkDid`, `mainLinkDid`) has a
  /// new ratchet identity key, so "main device replaced" (navia's `docs/protocol.md`, 7.6). The
  /// pair is blocked until `confirmMainReplaced(ownDeviceId:)`. It is kept in `sync_revs`, which a
  /// backup and the link snapshot never carry.
  ///
  /// - Returns: whether the pair is the link pair to a main device; false for any other pair.
  public func markMainReplaced(ourLinkDid: String, mainLinkDid: String) async throws -> Bool {
    try await database.write { db in
      guard
        let id = try String.fetchOne(
          db,
          sql: """
            SELECT id FROM own_devices WHERE link_our_did = :our AND link_peer_did = :peer \
            AND main = 1
            """,
          arguments: ["our": ourLinkDid, "peer": mainLinkDid])
      else { return false }
      try db.execute(
        sql: "INSERT OR REPLACE INTO sync_revs (key, rev) VALUES (?, 1)",
        arguments: [Self.replacedPrefix + id])
      return true
    }
  }

  /// The main device whose replacement the person has not yet confirmed.
  public func replacedMain() async throws -> OwnDeviceRecord? {
    try await database.read { db in
      try OwnDeviceRecord.fetchOne(
        db,
        sql: """
          SELECT * FROM own_devices WHERE main = 1 AND ('\(Self.replacedPrefix)' || id) IN \
          (SELECT key FROM sync_revs)
          """)
    }
  }

  /// Whether the main device `ownDeviceId` is replaced and not yet confirmed.
  public func isMainReplaced(ownDeviceId: String) async throws -> Bool {
    try await database.read { db in
      try Bool.fetchOne(
        db, sql: "SELECT EXISTS (SELECT 1 FROM sync_revs WHERE key = ?)",
        arguments: [Self.replacedPrefix + ownDeviceId]) ?? false
    }
  }

  /// The person confirmed on this device that the main device was replaced on purpose. The new one
  /// has not said its level yet, and what was raised here was told to the old one.
  public func confirmMainReplaced(ownDeviceId: String) async throws {
    try await database.write { db in
      try db.execute(
        sql: "DELETE FROM sync_revs WHERE key = ?",
        arguments: [Self.replacedPrefix + ownDeviceId])
      try Self.forgetLevels(db)
    }
  }

  /// This device has no main device any more: what one told says nothing of the next, and its
  /// `settings` are taken under any rev again.
  public func forgetMainSettings() async throws {
    try await database.write { db in
      try db.execute(sql: "DELETE FROM sync_revs WHERE key = 'settings'")
      try Self.forgetLevels(db)
    }
  }

  private static func forgetLevels(_ db: Database) throws {
    try db.execute(
      sql: "DELETE FROM sync_revs WHERE key IN (?, ?, ?, ?, ?, ?)",
      arguments: [
        toldKeys.level, toldKeys.rev, raisedKeys.level, raisedKeys.rev, sentLevelKey,
        untakenLevelKey,
      ])
  }

  /// The removed devices whose `unlink` is still owed, each with the pair it is owed over.
  public func owedUnlinks() async throws -> [OwnDeviceRecord] {
    try await database.read { db in
      try Row.fetchAll(
        db, sql: "SELECT device_id, link_our_did, link_peer_did FROM pending_unlinks ORDER BY rowid"
      ).map {
        let id: String = $0["device_id"]
        let main = id.hasPrefix(Self.leftMainPrefix)
        return OwnDeviceRecord(
          id: main ? String(id.dropFirst(Self.leftMainPrefix.count)) : id, name: "", platform: "",
          main: main, linkOurDid: $0["link_our_did"], linkPeerDid: $0["link_peer_did"])
      }
    }
  }

  /// Marks the row of a main device this one left; every other row is a device that was removed.
  private static let leftMainPrefix = "main:"

  private static func owedId(_ device: OwnDeviceRecord) -> String {
    device.main ? leftMainPrefix + device.id : device.id
  }

  /// Keeps `device` and its pair until it is told that the pair is over.
  public func oweUnlink(_ device: OwnDeviceRecord) async throws {
    try await database.write { db in
      try db.execute(
        sql:
          "INSERT OR REPLACE INTO pending_unlinks (device_id, link_our_did, link_peer_did) VALUES (?, ?, ?)",
        arguments: [Self.owedId(device), device.linkOurDid, device.linkPeerDid])
    }
  }

  /// `device` was told: the debt is paid.
  public func settleUnlink(_ device: OwnDeviceRecord) async throws {
    try await database.write { db in
      try db.execute(
        sql: "DELETE FROM pending_unlinks WHERE device_id = ?", arguments: [Self.owedId(device)])
    }
  }

  public func deleteOwnDevice(id: String) async throws {
    try await database.write { db in
      try db.execute(
        sql: "DELETE FROM sync_revs WHERE key IN (?, ?, ?, ?, ?, ?)",
        arguments: [
          Self.replacedPrefix + id, Self.codePrefix + id, Self.ringsAgainPrefix + id,
          Self.relinkOwedPrefix + id, Self.relinkKeptPrefix + id, Self.givesClosingsPrefix + id,
        ])
      try db.execute(sql: "DELETE FROM own_devices WHERE id = :id", arguments: ["id": id])
      // What a device that is gone reported, and what a main device that is gone had said
      try db.execute(
        sql: """
          DELETE FROM sync_revs WHERE substr(key, 1, length(:prefix)) = :prefix \
          AND instr(key, char(10) || :id || char(10)) > 0
          """,
        arguments: ["prefix": Self.heldKeysPrefix, "id": id])
      try db.execute(
        sql: """
          DELETE FROM sync_revs WHERE key = ? AND NOT EXISTS \
          (SELECT 1 FROM own_devices WHERE main = 1)
          """,
        arguments: [Self.mainHoldsKey])
      // A raise kept for a linked device is nobody's once none is linked
      try db.execute(
        sql: """
          DELETE FROM sync_revs WHERE key = ? AND NOT EXISTS \
          (SELECT 1 FROM own_devices WHERE link_peer_did <> '')
          """,
        arguments: [Self.untakenLevelKey])
      // Where our roots moved is told to linked devices only: with none, nothing is kept of it
      try db.execute(
        sql: """
          DELETE FROM sync_revs WHERE substr(key, 1, length(:prefix)) = :prefix AND NOT EXISTS \
          (SELECT 1 FROM own_devices WHERE link_peer_did <> '')
          """,
        arguments: ["prefix": Self.movedRootPrefix])
      try db.execute(
        sql: "DELETE FROM sync_outbox WHERE device_id = :id", arguments: ["id": id])
      try db.execute(
        sql: "DELETE FROM ring_given WHERE device_id = :id", arguments: ["id": id])
    }
  }

  /// Empties `own_devices` and the sync queue, as a device does that leaves its account.
  public func deleteAllOwnDevices() async throws {
    try await database.write { db in
      try db.execute(sql: "DELETE FROM own_devices")
      try db.execute(
        sql:
          "DELETE FROM sync_revs WHERE key LIKE '\(Self.replacedPrefix)%' OR key LIKE '\(Self.codePrefix)%'"
      )
      for prefix in [
        Self.movedRootPrefix, Self.firstWritePrefix, Self.ringsAgainPrefix, Self.relinkOwedPrefix,
        Self.relinkKeptPrefix, Self.resignedPrefix, Self.unsettledPrefix, Self.setupAskedPrefix,
        Self.setupSeenPrefix, Self.setupOfferedPrefix, Self.heldKeysPrefix, Self.mainHoldsKey,
        Self.givesClosingsPrefix,
      ] {
        try db.execute(
          sql: "DELETE FROM sync_revs WHERE substr(key, 1, length(:prefix)) = :prefix",
          arguments: ["prefix": prefix])
      }
      try Self.forgetLevels(db)
      try db.execute(sql: "DELETE FROM sync_outbox")
      try db.execute(sql: "DELETE FROM pending_unlinks")
      try db.execute(sql: "DELETE FROM device_closings")
      try db.execute(
        sql: """
          DELETE FROM sync_revs WHERE key LIKE 'closings-asked:%' OR key LIKE 'closings-cut:%'
          """)
      try db.execute(sql: "DELETE FROM ring_given")
      try db.execute(sql: "DELETE FROM ring_tokens")
    }
  }
}
