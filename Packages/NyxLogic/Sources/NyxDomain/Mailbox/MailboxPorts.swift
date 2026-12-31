import Foundation
import NyxFoundation
import NyxProtocol

/// Whether the person's `PrivacyLevel` is `.maximum`, which decides how the next contact, scan or
/// group gets its DID. Turning it off changes only that: a chat already on a mailbox stays there.
public protocol MaximumAnonymityRepository: Sendable {
  /// Whether new contacts get a mailbox now.
  var isOn: Bool { get }

  /// The choice now and each change of it.
  func observe() -> AsyncStream<Bool>
}

/// How many 1:1 chats there are, how many of them already run on a mailbox, and how many of the
/// rest wait for the contact to answer their move. `waitingBack` counts the chats that wait for the
/// answer to their move back to the main account. `back` marks the view of a lower level, where
/// `moved` counts the chats that are off their mailbox and `waiting` those that wait to be. `quiet`
/// of the chats left were asked and did not follow: the contact has not answered for two weeks, or
/// the mediator refused the last attempt; `quietBack` counts them for the move back.
public struct MailboxMigrationProgress: Sendable, Hashable {
  public let moved: Int
  public let total: Int
  public let waiting: Int
  public let waitingBack: Int
  public let back: Bool
  public let quiet: Int
  public let quietBack: Int

  public init(
    moved: Int, total: Int, waiting: Int = 0, waitingBack: Int = 0, back: Bool = false,
    quiet: Int = 0, quietBack: Int = 0
  ) {
    self.moved = moved
    self.total = total
    self.waiting = waiting
    self.waitingBack = waitingBack
    self.back = back
    self.quiet = quiet
    self.quietBack = quietBack
  }

  /// Every chat left to move waits for its contact, so no move of ours is due in the coming days.
  public var onlyWaiting: Bool { waiting > 0 && moved + waiting == total }

  /// Every chat left to move is a quiet one.
  public var onlyQuiet: Bool { quiet > 0 && moved + quiet == total }

  /// What the strip above the chat list shows of a view of `shown(atMaximum:)`: the move without the
  /// quiet chats, whose contact may never follow and would keep it there for good; nil when no other
  /// chat is left to move.
  public var inStrip: MailboxMigrationProgress? {
    let rest = total - quiet
    guard moved < rest else { return nil }
    return MailboxMigrationProgress(moved: moved, total: rest, waiting: waiting, back: back)
  }

  /// What to show at a level: the move onto mailboxes at Maximum, the move back below it, and
  /// nothing while no chat is left to move.
  public func shown(atMaximum: Bool) -> MailboxMigrationProgress? {
    let view =
      atMaximum
      ? self
      : MailboxMigrationProgress(
        moved: total - moved, total: total, waiting: waitingBack, back: true, quiet: quietBack)
    return view.total > 0 && view.moved < view.total ? view : nil
  }
}

/// What the screens and the other lanes read of the mailboxes: the chats that run on one, how far
/// the move of the older chats is, which mailbox a wake key belongs to, and how long ago each was
/// last connected.
public protocol MailboxDirectory: Sendable {
  /// The ids of the conversations that run on a mailbox, read again as they change.
  func mailboxConversationIds() -> AsyncStream<Set<String>>

  /// The progress of the move, read again as it changes.
  func progress() -> AsyncStream<MailboxMigrationProgress>

  /// Every mailbox of this phone with the epoch milliseconds of its last accepted AUTH.
  func activities() async throws -> [MailboxActivityRow]

  /// The wake key and DID of every mailbox that is not closed.
  func wakeKeyOwners() async throws -> [(wakeKey: Data, did: String)]

  /// The mailbox that serves `conversationId`, or nil.
  func mailboxDid(conversationId: String) async throws -> String?

  /// The socket a mark on `did` goes on: the mailbox that `did` is, or that the chat or group of
  /// `did` runs on; the main socket for a DID of a chat that runs there; `.unknown` for a DID no
  /// chat of ours names or whose mailbox is closed.
  func socket(ofMarkOn did: String) async throws -> MarkSocket
}

public struct MailboxActivityRow: Sendable, Equatable {
  public let did: String
  public let lastAuthAtMs: Int64
  /// Something the person did waits for this mailbox and is newer than `lastAuthAtMs`.
  public let owes: Bool

  public init(did: String, lastAuthAtMs: Int64, owes: Bool = false) {
    self.did = did
    self.lastAuthAtMs = lastAuthAtMs
    self.owes = owes
  }
}

/// The links of the mailboxes, as the data layer drives them: each mailbox's own socket and
/// control, never the main one. `MailboxLinks` implements it.
public protocol MailboxChannel: WhistleControl {
  /// Wakes the link of `mailboxDid` and waits for it to authenticate; false when `timeout` runs out.
  func bringUp(_ mailboxDid: String, timeout: Duration) async -> Bool

  /// Keeps the link open until `unpin`. Calls nest.
  func pin(_ mailboxDid: String)

  func unpin(_ mailboxDid: String)

  /// Sends `envelope`, which is sealed in the session of `oldDid` and `to`, through the socket of
  /// `mailboxDid` and no other: the rebind of a chat. Waits for the link to come up.
  ///
  /// - Throws: `RatchetNoSessionError` when the pair has no session.
  func sendRotation(mailboxDid: String, from oldDid: String, to: String, envelope: String)
    async throws -> AckResult

  /// Tells the mediator the mailbox is over and gives its link up.
  ///
  /// - Returns: true when the mediator confirmed the close; false when the link did not come up or
  ///   no answer came, and the mailbox is left to the mediator's sweep.
  @discardableResult
  func close(_ mailboxDid: String) async -> Bool

  /// A mailbox that never came to be: `mailbox-close` goes only when its link has authenticated,
  /// nothing is dialled for it, and the link is given up either way.
  func abandon(_ mailboxDid: String) async
}

/// Where the wake key of a new mailbox is kept for the closed app (`WakeTagStore`), and the refresh
/// task that reads the log is asked for.
public protocol WakeKeyRegistry: Sendable {
  func register(wakeKey: Data) throws
}

/// The marks the wallet puts on mailbox DIDs go on that mailbox's own socket (`docs/protocols/pay.md`).
public protocol MailboxFunding: Sendable {
  /// Funds a new mailbox's own mark on its own socket, when the wallet holds a token. A wallet with
  /// none, or a mediator that cannot take the frame now, is no failure: the first send funds it.
  func fundNew(mailboxDid: String) async
}

/// Ends the mailbox of a chat or invite that is over, so that nothing of it stays on the mediator
/// or on this phone.
public protocol MailboxClosing: Sendable {
  /// Whether `did` is a mailbox of ours that is not closed.
  func isOpenMailbox(_ did: String) async -> Bool

  /// Tells the mediator that `ourDid`, when it is one of our mailboxes, is over (retrying while the
  /// mediator cannot be reached), then marks its row closed, then forgets the pay marks of
  /// `ourDid` and of `peerDids`. Returns once all of it is done, which may take a while: callers do
  /// not wait for it on a screen.
  func closeMailbox(ourDid: String, peerDids: [String]) async
}

/// Brings a fresh receive DID into use: a pairwise DID of the normal mode, or a mailbox of the
/// maximum anonymity mode that is recorded, connected and registered before it is returned.
public protocol ReceiveDidFactory: Sendable {
  /// - Returns: the new DID, or why none could be made. With the mode on a mailbox DID comes back
  ///   only once its link is authenticated; it never falls back to a main-socket DID.
  func mint(serviceEndpoint: String, routingKeys: [String]) async -> AppResult<String>
}
