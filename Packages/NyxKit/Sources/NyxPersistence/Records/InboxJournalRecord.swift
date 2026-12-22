import GRDB

/// A row of `inbox_journal`: nyx-android's `InboxJournalEntity`
/// (`data/local/database/entity/InboxJournalEntity.kt`), one inbound frame the app has taken in,
/// from the moment it is unpacked until its handlers have run and its delivery is ACKed.
///
/// The journal is the only record that a frame was seen. A row is written in the same transaction
/// that decides the frame is new, with the unpacked document the handlers read in `payload`, so a
/// process that dies after the commit still has what it needs to run the handlers again at the
/// next session start. The ACK follows the handlers, never the row.
///
/// Two keys, both unique: `frameDigest`, the primary key, the SHA-256 of the frame as the mediator
/// stored it, so every delivery of one stored frame lands on one row; and (`senderDid`,
/// `messageId`), so a member of a group who knows another sender's in-flight id cannot make that
/// sender's message a duplicate, and a sender that packs the same message again lands on the row
/// of the first.
///
/// Its description names the state and the counts only: the digest, the DIDs, the id and the
/// payload are the metadata this app protects.
public struct InboxJournalRecord: Codable, Sendable, Hashable, FetchableRecord, PersistableRecord,
  CustomStringConvertible, CustomDebugStringConvertible
{
  public static let databaseTableName = "inbox_journal"

  public var frameDigest: String
  public var senderDid: String
  public var messageId: String
  /// The document the handlers read; nil once the row is `DONE` or `DEAD`, so no plaintext
  /// outlives its processing.
  public var payload: String?
  /// An `InboxJournalState` name.
  public var state: String
  /// How many runs of the handlers this row has had: a run is counted when it starts, and given
  /// back when the session closed under it.
  public var attempts: Int
  /// When the row was written, in milliseconds since 1970.
  public var receivedAt: Int64

  public init(
    frameDigest: String,
    senderDid: String,
    messageId: String,
    payload: String?,
    state: String,
    attempts: Int = 0,
    receivedAt: Int64
  ) {
    self.frameDigest = frameDigest
    self.senderDid = senderDid
    self.messageId = messageId
    self.payload = payload
    self.state = state
    self.attempts = attempts
    self.receivedAt = receivedAt
  }

  /// The columns, under Room's names.
  enum CodingKeys: String, CodingKey, CaseIterable {
    case frameDigest = "frame_digest"
    case senderDid = "sender_did"
    case messageId = "message_id"
    case payload
    case state
    case attempts
    case receivedAt = "received_at"
  }

  public var description: String {
    "InboxJournalRecord(state=\(state), attempts=\(attempts), hasPayload=\(payload != nil))"
  }

  public var debugDescription: String { description }
}

/// Where a journal row stands, stored by name in `inbox_journal.state`.
public enum InboxJournalState: String, Sendable, CaseIterable {
  /// Written, handlers not yet run to the end; the row is replayed at the next session start.
  case pending = "PENDING"
  /// The handlers ran to the end; the row keeps only its keys.
  case done = "DONE"
  /// The handlers failed `AppConstants.WebSocket.inboxMaxHandlerAttempts` times; the frame is
  /// given up on.
  case dead = "DEAD"
}
