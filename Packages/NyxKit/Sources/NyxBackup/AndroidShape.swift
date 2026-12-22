import Foundation
import NyxArchiveFormat
import NyxFoundation
import NyxPersistence

/// Where an iOS table is not the shape of nyx-android's: the archive holds Android's rows, so a
/// backup made on either platform restores on the other.
///
/// - `group_members.moved_to` is the successor of a member who moved to a new group DID. iOS keeps
///   it in `group_member_moves`, keyed by the group and the retired DID.
/// - `group_leave_outbox.not_before` is the earliest a leave from one of our group DIDs may go.
///   iOS keeps it in `group_leave_delay`, keyed by the group and that DID, one delay for all the
///   leaves from it.
/// - `mailboxes` has the same columns, but `wake_key` is the text of its base64url (a blob here),
///   `state` is `PREPARING`, `ACTIVE` or `CLOSING` (`pending`, `active`, `closed` here), and the
///   time a closed mailbox's `mailbox-close` is due is `old_close_at` (`close_at` here, because a
///   moved chat's `old_close_at` is another time). `renew_due_at` and `orphan_seen_at` are iOS's
///   own and are not written; a restored mailbox is judged an orphan again from the restore on and
///   draws a new renewal time.
///
/// `pay_tokens` are not carried (see `ExportScope.excludedTables`), so none of the wallet needs a
/// shape here.
enum AndroidShape {
  /// The columns `group_members` rows are written with beside their own.
  static let groupMemberColumns = [
    "(SELECT m.to_did FROM group_member_moves AS m WHERE m.group_id = t.group_id "
      + "AND m.from_did = t.group_did) AS moved_to"
  ]

  /// The columns `group_leave_outbox` rows are written with beside their own.
  static let groupLeaveColumns = [
    "COALESCE((SELECT d.not_before FROM group_leave_delay AS d WHERE d.group_id = t.group_id "
      + "AND d.our_group_did = t.our_group_did), 0) AS not_before"
  ]

  private static let states: [(ios: String, android: String)] = [
    ("pending", "PREPARING"), ("active", "ACTIVE"), ("closed", "CLOSING"),
  ]

  /// `row` of `table` as Android writes it.
  static func export(_ table: String, _ row: ArchiveRow) -> ArchiveRow {
    guard table == "mailboxes" else { return row }
    var columns: [ArchiveRow.Column] = []
    let state = text(row["state"])
    let closing = state == "closed"
    for column in row.columns {
      switch column.name {
      case "renew_due_at", "close_at", "orphan_seen_at": continue
      case "wake_key":
        if case .blob(let key) = column.value {
          columns.append(.init("wake_key", .text(Base64Url.encode(key))))
        } else {
          columns.append(column)
        }
      case "state":
        let mapped = states.first { $0.ios == state }?.android ?? state ?? ""
        columns.append(.init("state", .text(mapped)))
      case "old_close_at" where closing:
        columns.append(.init("old_close_at", row["close_at"] ?? .integer(0)))
      default: columns.append(column)
      }
    }
    return ArchiveRow(columns)
  }

  /// `row` of `table` as an iOS database holds it.
  ///
  /// - Throws: `ArchiveError.corrupt` for a mailbox whose key is not base64url or whose state is
  ///   none of Android's.
  static func restore(_ table: String, _ row: ArchiveRow) throws -> ArchiveRow {
    guard table == "mailboxes" else { return row }
    var columns: [ArchiveRow.Column] = []
    var closing = false
    for column in row.columns {
      switch column.name {
      case "wake_key":
        guard case .text(let encoded) = column.value, let key = Base64Url.decode(encoded) else {
          throw ArchiveError.corrupt
        }
        columns.append(.init("wake_key", .blob(Array(key))))
      case "state":
        guard let mapped = states.first(where: { $0.android == text(column.value) })?.ios else {
          throw ArchiveError.corrupt
        }
        closing = mapped == "closed"
        columns.append(.init("state", .text(mapped)))
      default: columns.append(column)
      }
    }
    if closing, let due = row["old_close_at"] {
      columns.append(.init("close_at", due))
    }
    return ArchiveRow(columns)
  }

  /// What `row` of `table`, just inserted, holds for a table iOS keeps beside it.
  static func afterInsert(_ table: String, _ row: ArchiveRow, _ session: BackupSession) throws {
    switch table {
    case "group_members":
      guard case .text(let to)? = row["moved_to"], !to.isEmpty,
        let group = row["group_id"], let from = row["group_did"]
      else { return }
      try session.execute(
        "INSERT OR REPLACE INTO group_member_moves (group_id, from_did, to_did) VALUES (?, ?, ?)",
        [group, from, .text(to)])
    case "group_leave_outbox":
      guard case .integer(let notBefore)? = row["not_before"], notBefore > 0,
        let group = row["group_id"], let did = row["our_group_did"]
      else { return }
      try session.execute(
        """
        INSERT INTO group_leave_delay (group_id, our_group_did, not_before) VALUES (?, ?, ?) \
        ON CONFLICT (group_id, our_group_did) DO UPDATE SET \
        not_before = MAX(not_before, excluded.not_before)
        """,
        [group, did, .integer(notBefore)])
    default: return
    }
  }

  private static func text(_ value: RowValue?) -> String? {
    if case .text(let text)? = value { text } else { nil }
  }
}
