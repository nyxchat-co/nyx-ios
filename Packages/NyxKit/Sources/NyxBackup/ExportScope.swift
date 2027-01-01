import Foundation
import NyxArchiveFormat
import NyxNavia
import NyxPersistence
import NyxProtocol

/// The scope of an export could not be decided safely, so nothing may be written: the port of
/// nyx-android's `ExportScopeException`. The message names what could not be read, never a value.
struct ExportScopeError: Error, Equatable, CustomStringConvertible {
  let message: String

  init(_ message: String) {
    self.message = message
  }

  var description: String { message }
}

/// One table of the archive: its name and the SQL condition that decides which rows leave the
/// device. The port of `TableSpec`.
struct TableSpec: Sendable, Equatable {
  let name: String

  /// A SQL condition over the table's own columns, or nil to take every row.
  let condition: String?

  /// The column holding a DID that must not be a whistle DID, or nil.
  let didColumn: String?

  /// Columns of Android's row that iOS keeps elsewhere, as `SELECT` expressions over the table
  /// aliased `t`; they follow the table's own columns.
  let columns: [String]

  /// Columns that leave as null.
  let blanked: Set<String>

  /// Messages and what goes with them: a backup file may leave a damaged row of such a table out.
  /// In any other table damage fails the export.
  let mayBeLost: Bool

  /// For a row that belongs to another table's row: what `condition` says with a subquery, for an
  /// export that cannot run it.
  let parent: ParentRow?

  init(
    _ name: String, _ condition: String?, didColumn: String? = nil, columns: [String] = [],
    blanked: Set<String> = [], mayBeLost: Bool = false, parent: ParentRow? = nil
  ) {
    self.name = name
    self.condition = condition
    self.didColumn = didColumn
    self.columns = columns
    self.blanked = blanked
    self.mayBeLost = mayBeLost
    self.parent = parent
  }

  /// The query for the rows of the table that may leave, in the order they were inserted.
  var selectSQL: String {
    selectList + " FROM \(name) AS t" + (condition.map { " WHERE \($0)" } ?? "")
      + " ORDER BY t.rowid"
  }

  /// `selectSQL` for the rows `rowids` alone, each looked up by its rowid: a scan would step onto
  /// the damaged pages between them. Without `conditional`, for a row its `parent` decides on.
  func selectSQL(rowids: some Sequence<Int64>, conditional: Bool) -> String {
    selectList + " FROM \(name) AS t NOT INDEXED WHERE t.rowid IN ("
      + rowids.map(String.init).joined(separator: ",") + ")"
      + (conditional ? condition.map { " AND (\($0))" } ?? "" : "") + " ORDER BY t.rowid"
  }

  private var selectList: String { "SELECT t.*" + columns.map { ", \($0)" }.joined() }

  /// The query for how many rows the condition takes, before the DID column's filter.
  var countSQL: String {
    "SELECT COUNT(*) FROM \(name)" + (condition.map { " WHERE \($0)" } ?? "")
  }
}

/// The row of `table` that the `column` of a child row names.
struct ParentRow: Sendable, Equatable {
  let column: String
  let table: String
}

/// The navia store categories the archive carries, and the two it only reads: the port of
/// `NaviaCategory`.
enum NaviaCategory {
  static let secret = "secret"
  static let pendingConnections = "pending_connections"
  static let pendingWhistles = "pending_whistles"

  /// The registry of whistle accounts, read for the DID in each value and never written to the
  /// archive.
  static let whistleAccounts = NaviaManager.whistleAccountsCategory

  /// The registry of mailbox accounts of the maximum anonymity mode: unlike the whistles', it is
  /// carried, so a restored phone keeps its mailboxes.
  static let mailboxAccounts = NaviaManager.mailboxAccountsCategory

  /// Carried as they are (the `secret` ones after the whistle filter).
  static let carried = [secret, pendingConnections, mailboxAccounts]
}

/// A DID, compared and hashed by its UTF-8 bytes: Kotlin compares the code units of its strings,
/// where Swift's `String` equality takes canonically equivalent text for the same.
private struct DidKey: Hashable, Sendable {
  let bytes: [UInt8]

  init(_ text: String) {
    bytes = Array(text.utf8)
  }
}

/// The one place that decides what leaves the device: Nyx does not carry whistle threads. The port
/// of nyx-android's `ExportScope.kt`, with the same rules, the same SQL and the same order of
/// tables.
///
/// Whistle data is every row of a conversation that is not a plain DIRECT, GROUP or NOTE_TO_SELF
/// one (so a WHISTLE conversation, and one whose type is missing or unknown). The note to self is
/// plain: it is an ordinary conversation of ours, with no peer and no DID, and a restore brings it
/// back as the account's one note chat. What hangs off a whistle conversation (messages,
/// recipients, attachments, previews, link thumbs), `whistle_features`, the navia
/// `pending_whistles` category, and every navia `secret` whose id starts with a whistle DID. The
/// navia `whistle_accounts` registry is read for the DID in each value, which joins the whistle
/// DIDs, and is never carried. An entry whose value names no DID stops the export, because the DID
/// to keep out would be unknown.
///
/// The rules fail closed:
/// - conversation-bound tables are an allow-list by conversation (a row is taken only when its
///   conversation is DIRECT, GROUP or NOTE_TO_SELF); a row that cannot be tied to one is left out;
/// - group tables are taken unless their `group_id` names a conversation that is not DIRECT, GROUP
///   or NOTE_TO_SELF (a pending incoming invite has no conversation yet and is legitimate);
/// - a secret whose id is not `did:...#key` is left out;
/// - a whistle conversation whose participants cannot be parsed, or a pending whistle record that
///   cannot be parsed, stops the export, because the DIDs to keep out would be unknown.
struct ExportScope: Sendable {
  private let whistleDids: Set<DidKey>
  private let ownDids: Set<DidKey>
  private let forLink: Bool
  private let forHistory: Bool

  private init(
    whistleDids: Set<DidKey>, ownDids: Set<DidKey>, forLink: Bool = false,
    forHistory: Bool = false
  ) {
    self.whistleDids = whistleDids
    self.ownDids = ownDids
    self.forLink = forLink
    self.forHistory = forHistory
  }

  /// The tables to carry, in foreign-key order. `whistle_features` is not among them.
  var tables: [TableSpec] {
    if forLink { return Self.linkTables }
    return forHistory ? Self.historyTables : Self.tables
  }

  /// The same scope for the history a main device hands a linked one over the LAN (navia's
  /// `docs/protocol.md`, 7.7, "Linking, in order"): the messages the link snapshot left out, with
  /// their reactions, recipients, previews and attachments, and nothing else. No secret.
  func history() -> ExportScope {
    ExportScope(whistleDids: whistleDids, ownDids: ownDids, forHistory: true)
  }

  /// The same scope for the snapshot that links a device (navia's `docs/protocol.md`, 7.7): the
  /// contacts, chats, groups and device directory, and nothing else. No message, no attachment, no
  /// queued frame, no code and no secret at all: every navia entry is left out, so no key of the
  /// account leaves the main device.
  func link() -> ExportScope {
    ExportScope(whistleDids: whistleDids, ownDids: ownDids, forLink: true)
  }

  /// Whether the row of `table` with these values may leave the device.
  func keepRow(_ table: TableSpec, _ row: ArchiveRow) -> Bool {
    guard let column = table.didColumn else { return true }
    guard case .text(let did)? = row[column] else { return false }
    return !whistleDids.contains(DidKey(did))
  }

  /// Whether a navia `secret` with this id may leave the device: an allow-list. Its DID must be
  /// one of ours, named by a carried non-whistle row (our own participant of a DIRECT or GROUP
  /// conversation, a group DID of ours, a DID of a carried pending connection, the mediator DID),
  /// and not a whistle DID. A key nothing carried names, an orphaned whistle key included, stays.
  func keepSecret(_ id: String) -> Bool {
    if forLink || forHistory { return false }
    // An id with no `#` has no DID before it: Kotlin's `missingDelimiterValue = ""`
    guard id.utf8.contains(UInt8(ascii: "#")) else { return false }
    let did = Self.substringBeforeHash(id)
    guard Self.isDid(did) else { return false }
    let key = DidKey(did)
    return ownDids.contains(key) && !whistleDids.contains(key)
  }

  /// Whether a navia entry of a carried `category` may leave. A `secret` is judged by its id; any
  /// other entry is dropped when its text names a whistle DID.
  func keepNaviaEntry(category: String, key: String, value: [UInt8]) -> Bool {
    if forLink || forHistory { return false }
    if category == NaviaCategory.secret { return keepSecret(key) }
    if whistleDids.isEmpty { return true }
    let text = Array(String(decoding: value, as: UTF8.self).utf8)
    let keyBytes = Array(key.utf8)
    return !whistleDids.contains { did in
      Self.contains(text, did.bytes) || Self.contains(keyBytes, did.bytes)
    }
  }

  // MARK: The rules

  /// The types of a plain conversation: the only ones whose content is carried.
  private static let plainTypes = "'DIRECT','GROUP','NOTE_TO_SELF'"
  private static let plainConversations =
    "SELECT id FROM conversations WHERE type IN (\(plainTypes))"
  private static let otherConversations =
    "SELECT id FROM conversations WHERE type IS NULL OR type NOT IN (\(plainTypes))"
  /// A message of a plain conversation that is carried: not a disappearing one and not a view-once
  /// one, which are meant to leave no copy. Neither is a scheduled one: restored elsewhere it would
  /// be sent there as well as here.
  private static let carriedMessage =
    "conversation_id IN (\(plainConversations)) AND ttl_secs IS NULL AND view_once = 0 "
    + "AND status <> 'SCHEDULED'"
  private static let plainMessages = "SELECT id FROM messages WHERE \(carriedMessage)"
  private static let notWhistleGroup = "group_id NOT IN (\(otherConversations))"

  private static let ofMessage = ParentRow(column: "message_id", table: "messages")

  static let tables: [TableSpec] = [
    TableSpec("contacts", nil, didColumn: "did"),
    TableSpec("conversations", "type IN (\(plainTypes))"),
    // The mailboxes of a plain conversation and the ones no conversation owns yet
    TableSpec(
      "mailboxes", "conversation IS NULL OR conversation IN (\(plainConversations))",
      didColumn: "did"),
    TableSpec(
      "conversation_avatars", "conversation_id IN (\(plainConversations))", mayBeLost: true),
    TableSpec("contact_pictures", "conversation_id IN (\(plainConversations))", mayBeLost: true),
    TableSpec("account_avatar", nil),
    TableSpec("messages", carriedMessage, mayBeLost: true),
    TableSpec(
      "message_reactions", "message_id IN (\(plainMessages))", mayBeLost: true, parent: ofMessage),
    TableSpec(
      "message_control_outbox",
      "kind NOT IN ('GCALL_START', 'GCALL_END') AND conversation_id IN (\(plainConversations))"),
    TableSpec("message_tombstones", "conversation_id IN (\(plainConversations))"),
    TableSpec(
      "link_preview_thumbs", "message_id IN (\(plainMessages))", mayBeLost: true,
      parent: ofMessage),
    TableSpec(
      "message_recipients", "message_id IN (\(plainMessages))", mayBeLost: true, parent: ofMessage),
    TableSpec(
      "attachments", "message_id IN (\(plainMessages))", mayBeLost: true, parent: ofMessage),
    TableSpec(
      "attachment_previews",
      "attachment_id IN (SELECT id FROM attachments WHERE message_id IN (\(plainMessages)))",
      mayBeLost: true, parent: ParentRow(column: "attachment_id", table: "attachments")),
    // The activation codes the person redeemed; the wallet's tokens are `pay_tokens`, not carried
    TableSpec("pay_codes", nil),
    // The signed device lists and the devices they name, and the other devices of the account
    TableSpec("device_lists", nil),
    TableSpec("devices", nil),
    TableSpec("own_devices", nil),
    // One that waits for its turn stays with the device that queued it: 1.0.2 has no such state,
    // and another device would send it again
    TableSpec("group_invites", "\(notWhistleGroup) AND status != 'QUEUED'"),
    TableSpec("incoming_group_invites", notWhistleGroup),
    // `moved_to` of Android's row is the successor `group_member_moves` holds; `not_before` of a
    // leave is the delay `group_leave_delay` holds for its DID: both are written and read in
    // Android's columns (`AndroidShape`)
    TableSpec("group_members", notWhistleGroup, columns: AndroidShape.groupMemberColumns),
    TableSpec("group_roster_outbox", notWhistleGroup),
    TableSpec("group_leave_outbox", notWhistleGroup, columns: AndroidShape.groupLeaveColumns),
    TableSpec("group_remove_outbox", notWhistleGroup),
    TableSpec("group_invite_answer_outbox", notWhistleGroup),
    TableSpec("group_pending_removals", notWhistleGroup),
    TableSpec("ended_group_memberships", notWhistleGroup),
  ]

  /// The tables of the link snapshot, an allow-list: what a new device needs to know its account's
  /// chats and who it talks to. `own_devices` is carried empty: a link pair belongs to the two
  /// devices that made it. The messages and attachments, the frames this device owes, the entered
  /// codes and the mailboxes stay on the main device. So does the pair secret of a chat: only
  /// the main device shows and scans codes, and an unlinked device would keep it.
  private static let linkTableNames: Set<String> = [
    "contacts", "conversations", "conversation_avatars", "contact_pictures", "account_avatar",
    "message_tombstones",
    "device_lists", "devices", "own_devices", "group_invites", "incoming_group_invites",
    "group_members", "ended_group_memberships",
  ]

  static let linkTables: [TableSpec] = tables.filter { linkTableNames.contains($0.name) }.map {
    switch $0.name {
    case "own_devices": TableSpec($0.name, "0 = 1")
    case "conversations":
      TableSpec($0.name, $0.condition, columns: $0.columns, blanked: ["pair_secret"])
    default: $0
    }
  }

  // A history archive leaves out a message still being sent and an item that is mid-transfer: the
  // other device could not finish either
  private static let historyMessage = "\(carriedMessage) AND status <> 'SENDING'"
  private static let historyMessages = "SELECT id FROM messages WHERE \(historyMessage)"
  private static let historyItem =
    "message_id IN (\(historyMessages)) AND transfer_state IN ('AVAILABLE', 'REMOTE', 'EXPIRED')"

  /// The tables of the history archive, an allow-list: what the link snapshot leaves out of a chat.
  static let historyTables: [TableSpec] = [
    TableSpec("messages", historyMessage),
    TableSpec("message_reactions", "message_id IN (\(historyMessages))"),
    TableSpec("link_preview_thumbs", "message_id IN (\(historyMessages))"),
    TableSpec("message_recipients", "message_id IN (\(historyMessages))"),
    TableSpec("attachments", historyItem),
    TableSpec(
      "attachment_previews",
      "attachment_id IN (SELECT id FROM attachments WHERE \(historyItem))"),
  ]

  /// The attachment file names the history archive's items name.
  static let historyFilesSQL =
    "SELECT local_file FROM attachments WHERE local_file IS NOT NULL AND \(historyItem) "
    + "UNION SELECT source_uri FROM attachments WHERE source_uri IS NOT NULL AND source_uri NOT LIKE '%:%' "
    + "AND \(historyItem)"

  /// The tables of the database that are deliberately not carried.
  ///
  /// `inbox_journal` is the inbound journal, a record of the frames this install has taken in and
  /// nothing else; a restored device starts with an empty one. An old control frame the mediator
  /// delivers again after a restore is therefore not recognised as a duplicate, and does not need
  /// to be: every handler decides from the state the archive does carry, so the frame changes
  /// nothing. A message row keeps its (sender, wire id) key, so a replayed chat message or
  /// descriptor is a duplicate of it. A `group-leave` finds the member's tombstone
  /// (`group_members.left_at`) and a `group-remove` the removed member's, a roster that changes
  /// nothing is a no-op, a `group-invite-accept` has no pending invite left, a whistle close finds
  /// a CLOSED thread, and a `delivered` receipt moves a status that is already terminal.
  ///
  /// `message_pending_ops` holds the reactions and edits that arrived before their message: frames
  /// in flight, which a peer's resend or the next edit puts back, and which expire after 31 days.
  ///
  /// `group_pending_frames` holds the group messages that arrived before the roster naming their
  /// sender: frames in flight, which age out after 7 days and which a restored device has no
  /// roster to release.
  ///
  /// `group_member_moves` and `group_leave_delay` are Android's `moved_to` column of `group_members`
  /// and `not_before` column of `group_leave_outbox`: they travel in those columns of the rows
  /// (`AndroidShape`), so a move in progress goes on after a restore on either platform, and the
  /// tables themselves are never written.
  ///
  /// `chat_delete_outbox` holds the `chat-delete` frames of conversations deleted for everyone: a
  /// frame in flight that names two DIDs of a chat that is gone, never worth carrying.
  ///
  /// `pending_invitations` holds the connection invitations still waiting for an answer, which
  /// belong to a QR code this install offered and expire with it; the archive does not carry them,
  /// and the scanner has to scan again.
  ///
  /// `hidden_code` holds the salted tag of the secret code. It is device-local: the tag is made
  /// under this install's data keys, which an archive does not carry, so a copy would match nothing
  /// anywhere. The `is_hidden` column of `conversations` does travel, so a restored hidden chat
  /// stays hidden on every surface; with no code it is revealed by none until the user sets a new
  /// one (Settings, or the first Hide).
  ///
  /// `calls` is the call log and `call_seen` the dedupe set of call ids: neither is carried. A call
  /// is a moment of this install, and the dedupe set only guards against a replayed offer, which a
  /// restored device does not have queued. The `blocked` column of `conversations` does travel, so
  /// a blocked contact stays blocked.
  ///
  /// `group_calls` holds the group calls announced to this install and the secrets their rooms derive
  /// from: moments of this install, which end within 12 hours and never travel. `group_ring_keys`
  /// holds the keys our group DIDs are rung with and the members' keys: a restore makes and hands
  /// out new ones, so none travels.
  ///
  /// `diag_event` is the diagnostic log: events of this install that the user may send once, never
  /// part of an archive.
  ///
  /// `pay_tokens` are bearer secrets bound to the blind issuance of this install: a copy restored
  /// while this device lives on would race it for each token, both would spend it and the mediator
  /// would refuse the second as `spent`. `pay_pending_issue` holds blinding secrets of a batch that
  /// may already have been signed, `pay_funded` the DIDs this install marked this month: none
  /// travels, and the next epoch's batch is issued again. The activation codes (`pay_codes`) are the
  /// person's, not this install's, and do travel. Android excludes the same tables and its `pay_parked`, which iOS has not.
  ///
  /// `spares_in` and `spares_out` are the spare bundles parked with and by this device's own DIDs,
  /// and `sync_outbox` the items queued for the account's other devices, `sync_revs` the newest
  /// revision applied of them: each belongs to this install's keys and DIDs, which a restore
  /// replaces, so none is carried. `device_lists`,
  /// `devices` and `own_devices` travel: a restored device knows which devices each contact has
  /// and which are its own.
  ///
  /// `account` holds the display name, avatar and mediator DID. They travel in the settings record
  /// (`BackupPrefKeys`), as Android's do, not as a table of this device; our picture itself is the
  /// `account_avatar` table, which does travel.
  ///
  /// `ratchet_accounts`, `ratchet_sessions` and `ratchet_peers` hold the pairwise Olm state. They
  /// never leave the device: a restored session would reuse message keys the live one already
  /// spent, and a pickle is sealed under a key the archive does not carry anyway. A restored
  /// device finds it has no account for its DIDs, mints new ones and sends every peer an
  /// `init {restored}` (navia's `docs/protocol.md`); the DID secrets themselves are carried
  /// by the navia `secret` category as before.
  static let excludedTables: Set<String> = [
    "whistle_features", "inbox_journal", "pending_invitations", "message_pending_ops",
    "group_pending_frames", "chat_delete_outbox", "hidden_code", "account", "ratchet_accounts",
    "ratchet_sessions", "ratchet_peers", "calls", "call_seen", "pay_tokens", "pay_pending_issue",
    "pay_funded", "group_member_moves", "group_leave_delay", "group_calls", "spares_in",
    "spares_out", "sync_outbox", "sync_revs", "ring_tokens", "ring_given", "pending_unlinks",
    "diag_event", "group_ring_keys", "device_closings",
  ]

  /// The attachment file names the plain conversations' items name: the ciphertext file of an
  /// item and the local copy a re-encryption reads from (a `source_uri` without a scheme).
  static let attachmentFilesSQL =
    "SELECT local_file FROM attachments WHERE local_file IS NOT NULL AND message_id IN (\(plainMessages)) "
    + "UNION SELECT source_uri FROM attachments WHERE source_uri IS NOT NULL AND source_uri NOT LIKE '%:%' "
    + "AND message_id IN (\(plainMessages))"

  /// The columns of carried non-whistle rows that hold a DID of ours.
  private static let ownDidQueries = [
    "SELECT did FROM mailboxes",
    "SELECT moves_to FROM mailboxes WHERE moves_to IS NOT NULL",
    "SELECT group_did FROM group_members WHERE is_self = 1 AND \(notWhistleGroup)",
    "SELECT our_group_did FROM ended_group_memberships WHERE \(notWhistleGroup)",
    "SELECT our_group_did FROM group_leave_outbox WHERE \(notWhistleGroup)",
    "SELECT our_group_did FROM group_remove_outbox WHERE \(notWhistleGroup)",
    "SELECT our_group_did, our_pairwise_did FROM group_invite_answer_outbox WHERE \(notWhistleGroup)",
    "SELECT inviter_group_did, accepter_group_did FROM group_invites WHERE \(notWhistleGroup)",
    // The link DIDs of the devices of this account: a restored main device has to reach them
    "SELECT link_our_did FROM own_devices WHERE link_our_did <> ''",
  ]

  /// Builds the scope from the database, the raw `pending_whistles` entries of the navia store
  /// (read to learn their DIDs, never written to the archive) and the DIDs of the
  /// `whistle_accounts` registry.
  ///
  /// - Throws: `ExportScopeError` when the whistle DIDs cannot be established; what the database
  ///   throws.
  static func load(
    session: BackupSession,
    pendingWhistleValues: [[UInt8]],
    whistleAccountDids: [String],
    pendingConnectionValues: [[UInt8]] = [],
    mediatorDid: String? = nil
  ) throws -> ExportScope {
    var whistle: Set<DidKey> = []
    for row in try session.rows(
      "SELECT participants FROM conversations WHERE id IN (\(otherConversations))")
    {
      whistle.formUnion(try participantDids(text(of: row.columns.first?.value)))
    }
    for value in pendingWhistleValues { try collectDids(value, into: &whistle) }
    // The registry names every whistle DID ever made, a closed whistle's too
    whistle.formUnion(whistleAccountDids.map(DidKey.init))

    var own: Set<DidKey> = []
    if let mediatorDid, isDidPrefixed(mediatorDid) {
      own.insert(DidKey(substringBeforeHash(mediatorDid)))
    }
    for row in try session.rows(
      "SELECT participants FROM conversations WHERE id IN (\(plainConversations))")
    {
      if let json = try text(of: row.columns.first?.value) {
        for id in ConversationMapper.currentUserIds(json) { own.insert(DidKey(id)) }
      }
    }
    for sql in ownDidQueries {
      for row in try session.rows(sql) {
        for column in row.columns {
          if let value = try text(of: column.value) { own.insert(DidKey(value)) }
        }
      }
    }
    for value in pendingConnectionValues {
      do {
        try collectDids(value, into: &own)
      } catch is ExportScopeError {
        // An unreadable record names no DID; its keys, if any, stay out.
      }
    }
    return ExportScope(whistleDids: whistle, ownDids: own)
  }

  /// A scope from known DIDs, for tests.
  static func of(whistle: Set<String>, own: Set<String> = []) -> ExportScope {
    ExportScope(whistleDids: Set(whistle.map(DidKey.init)), ownDids: Set(own.map(DidKey.init)))
  }

  // MARK: Reading

  /// A column's value as `Cursor.getString` gives it: text as it is, a number as its text, null
  /// as nil. A BLOB cannot be read as text, which stops the export.
  private static func text(of value: RowValue?) throws -> String? {
    switch value {
    case nil, .null?: return nil
    case .text(let text)?: return text
    case .integer(let number)?: return String(number)
    case .real(let number)?: return String(number)
    case .blob?: throw ExportScopeError("A column that should hold text holds bytes")
    }
  }

  private static func participantDids(_ json: String?) throws -> Set<DidKey> {
    guard let json else { throw ExportScopeError("A whistle conversation has no participants") }
    // The same reader the whistle code uses, so a DID is judged by the form the app uses.
    let ids = ConversationMapper.participantIds(json)
    if ids.isEmpty || ids.contains(where: AndroidText.isBlank) {
      throw ExportScopeError("A whistle conversation's participants cannot be read")
    }
    return Set(ids.map(DidKey.init))
  }

  /// The whistle DID a `whistle_accounts` entry names in its value (the key is a digest of it).
  ///
  /// - Throws: `ExportScopeError` when the value is no stored record with a `did` field.
  static func whistleAccountDid(_ value: [UInt8]) throws -> String {
    let did: String
    do {
      did = try storedObject(value).optString("did")
    } catch {
      throw ExportScopeError("A whistle account record cannot be read")
    }
    guard isDidPrefixed(did) else {
      throw ExportScopeError("A whistle account record names no DID")
    }
    return did
  }

  /// The record a value written through the store's `insert` holds. The store keeps such a value
  /// as the JSON encoding of its text, so the object is inside a string literal.
  private static func storedObject(_ value: [UInt8]) throws(JSONError) -> JSONObject {
    var tokener = JSONTokener(String(decoding: value, as: UTF8.self))
    guard case .string(let record) = try tokener.nextValue() else {
      throw JSONError("Value is not a stored string")
    }
    return try JSONObject(parsing: record)
  }

  /// Every string of a pending-whistle record that looks like a DID.
  private static func collectDids(_ value: [UInt8], into dids: inout Set<DidKey>) throws {
    let object: JSONObject
    do {
      object = try storedObject(value)
    } catch {
      // The index record is a JSON object too; anything else is a record we cannot judge.
      throw ExportScopeError("A pending whistle record cannot be read")
    }
    collect(.object(object), into: &dids)
  }

  private static func collect(_ node: JSONValue?, into dids: inout Set<DidKey>) {
    switch node {
    case .string(let text)?:
      if isDidPrefixed(text) { dids.insert(DidKey(substringBeforeHash(text))) }
    case .object(let object)?:
      for entry in object.entries { collect(entry.value, into: &dids) }
    case .array(let array)?:
      for index in 0..<array.count { collect(array.opt(index), into: &dids) }
    default:
      break
    }
  }

  // MARK: Text

  private static let didPrefix = Array("did:".utf8)

  private static func isDidPrefixed(_ text: String) -> Bool {
    Array(text.utf8).starts(with: didPrefix)
  }

  /// A DID with something after `did:`.
  private static func isDid(_ text: String) -> Bool {
    isDidPrefixed(text) && text.utf8.count > didPrefix.count
  }

  /// Kotlin's `substringBefore('#')`: the text up to the first `#`, or all of it when there is
  /// none.
  private static func substringBeforeHash(_ text: String) -> String {
    let bytes = Array(text.utf8)
    guard let hash = bytes.firstIndex(of: UInt8(ascii: "#")) else { return text }
    return String(decoding: bytes[..<hash], as: UTF8.self)
  }

  /// Whether `needle` occurs in `haystack`, byte for byte.
  private static func contains(_ haystack: [UInt8], _ needle: [UInt8]) -> Bool {
    if needle.isEmpty { return true }
    return haystack.firstRange(of: needle) != nil
  }
}
