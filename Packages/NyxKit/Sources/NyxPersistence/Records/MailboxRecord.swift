import Foundation
import GRDB

/// Where a mailbox is in its life.
public enum MailboxState: String, Codable, Sendable {
  /// Minted, and not yet bound to a conversation that is open.
  case pending

  /// Bound to its conversation.
  case active

  /// Closed on the mediator; the row is kept until the conversation goes.
  case closed
}

/// A row of `mailboxes`: one mediator account of the maximum anonymity mode, a pairwise DID of ours
/// that speaks on its own socket over Tor (`docs/protocols/mailboxes.md`). Its DID is also in the
/// Navia store's `mailbox_accounts` registry, which the packs consult; this row holds what the app
/// itself needs of it.
///
/// `conversation` is nil while the DID waits on an invite nobody has answered, and `wakeKey` is the
/// key its one-time wake tags derive from. `established` and `lastAuthAt` follow the mediator's
/// last accepted AUTH, and `gen` counts the restores of this account, which the AUTH tells the
/// mediator so that an older phone is closed out. A mailbox a chat moved to from `oldDid` stays
/// `pending` until the peer's first frame confirms it; `rebindSentAt` is when the rebind left and
/// `closeOldAt` when the old DID is to be closed, 0 while either has not happened. A mailbox whose chat
/// moves back to the main account names the new DID in `movesTo` and uses `rebindSentAt`,
/// `confirmedAt` and `closeOldAt` for that move; a row has `oldDid` or `movesTo`, never both.
///
/// Its description names no column: the DID, the conversation and the key are the linkage.
public struct MailboxRecord: Codable, Hashable, Sendable, FetchableRecord, PersistableRecord,
  CustomStringConvertible, CustomDebugStringConvertible
{
  public static let databaseTableName = "mailboxes"

  public var did: String
  public var conversation: String?
  public var wakeKey: Data
  public var state: MailboxState
  public var established: Bool
  public var lastAuthAt: Int64
  public var gen: Int
  public var oldDid: String?
  public var rebindSentAt: Int64
  public var confirmedAt: Int64
  public var closeOldAt: Int64
  public var renewDueAt: Int64
  /// When the `mailbox-close` of this closed mailbox is due; 0 when none is owed.
  public var closeAt: Int64
  /// When this mailbox was first found with nothing naming it; 0 when it is named.
  public var orphanSeenAt: Int64
  public var movesTo: String?

  public init(
    did: String, conversation: String? = nil, wakeKey: Data, state: MailboxState = .pending,
    established: Bool = false, lastAuthAt: Int64 = 0, gen: Int = 0, oldDid: String? = nil,
    rebindSentAt: Int64 = 0, confirmedAt: Int64 = 0, closeOldAt: Int64 = 0, renewDueAt: Int64 = 0,
    closeAt: Int64 = 0, orphanSeenAt: Int64 = 0, movesTo: String? = nil
  ) {
    self.did = did
    self.conversation = conversation
    self.wakeKey = wakeKey
    self.state = state
    self.established = established
    self.lastAuthAt = lastAuthAt
    self.gen = gen
    self.oldDid = oldDid
    self.rebindSentAt = rebindSentAt
    self.confirmedAt = confirmedAt
    self.closeOldAt = closeOldAt
    self.renewDueAt = renewDueAt
    self.closeAt = closeAt
    self.orphanSeenAt = orphanSeenAt
    self.movesTo = movesTo
  }

  enum CodingKeys: String, CodingKey, CaseIterable {
    case did
    case conversation
    case wakeKey = "wake_key"
    case state
    case established
    case lastAuthAt = "last_auth_at"
    case gen
    case oldDid = "replaces"
    case rebindSentAt = "rebind_sent_at"
    case confirmedAt = "confirmed_at"
    case closeOldAt = "old_close_at"
    case renewDueAt = "renew_due_at"
    case closeAt = "close_at"
    case orphanSeenAt = "orphan_seen_at"
    case movesTo = "moves_to"
  }

  public var description: String { "MailboxRecord(state=\(state.rawValue))" }

  public var debugDescription: String { description }
}
