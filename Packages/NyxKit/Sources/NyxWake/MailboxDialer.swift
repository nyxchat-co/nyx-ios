import Foundation

/// What the scheduler knows of one mailbox of this phone: when its link last came up and when it
/// last carried a frame, epoch milliseconds, and whether something the person did waits for it
/// (`owes`).
public struct MailboxActivity: Sendable, Equatable {
  public let did: String
  public let lastConnectedAtMs: Int64
  public let lastTrafficAtMs: Int64
  public let owes: Bool

  public init(did: String, lastConnectedAtMs: Int64, lastTrafficAtMs: Int64, owes: Bool = false) {
    self.did = did
    self.lastConnectedAtMs = lastConnectedAtMs
    self.lastTrafficAtMs = lastTrafficAtMs
    self.owes = owes
  }
}

/// How `MailboxScheduler` brings a mailbox link up and down. The mailbox links implement it
/// (`MailboxLinks`); the scheduler never opens a socket itself, and a test hands in a fake.
public protocol MailboxDialer: Sendable {
  /// Every mailbox of this phone.
  func mailboxes() async -> [MailboxActivity]

  /// The DID of the mailbox whose wake key hashes to the slot `slot`, or nil.
  func mailbox(of slot: String) async -> String?

  /// Brings the link of `did` up, if it is not, and returns once it is authenticated; false when it
  /// could not be.
  func dial(_ did: String) async -> Bool

  /// A wake hit is about to dial `dids`.
  func woken(_ dids: Set<String>) async

  /// `dial(_:)` for the sweep, whose link-up alone carries what waits for one.
  func dialForSweep(_ did: String) async -> Bool

  /// In a session open for `age`, the mailbox the sweep is to take for a report that is overdue on
  /// it; nil when none is.
  func reportDue(openFor age: Duration) async -> String?

  /// The mailboxes the app does not dial by itself for now.
  func held() async -> Set<String>

  /// The mailboxes that wait only for a link-up of their own to write first: their hours are over,
  /// and neither a call nor a transfer is on their chat. The sweep hangs up and dials one of them
  /// whatever its link does.
  func awaitingFirstWrite() async -> Set<String>

  /// Closes the link of `did` once what it has in flight is done.
  func hangUp(_ did: String) async

  /// Sends the `mailbox-close` of one closed mailbox that is due, if one is. True when one was.
  func closeNextDue() async -> Bool

  /// Whether the link of `did` is up and authenticated now.
  func isUp(_ did: String) async -> Bool

  /// Whether a link can be dialled now, which it cannot while Tor is down; asked, Tor is started.
  func isReady() async -> Bool

  /// Returns once `isReady()`, or when cancelled.
  func awaitReady() async

  /// Nothing waits for the link of `did` any more: a dial that did not come up is not made again
  /// by itself.
  func giveUp(_ did: String) async
}

extension MailboxDialer {
  public func isReady() async -> Bool { true }
  public func awaitReady() async {}
  public func giveUp(_ did: String) async {}
}
