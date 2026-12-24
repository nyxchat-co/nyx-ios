/// What a mark of the mediator lets through for a month: `in` a forward to the DID, `ring` a ring
/// relay to it (`docs/protocols/pay.md`, "Token").
public enum PayMarkKind: String, Sendable, Hashable, CaseIterable {
  case `in`
  case ring
  /// A group call room opened from the DID (`navia/1.0/gcall-open`).
  case room
}

/// One DID to put a mark on.
public struct PayMark: Sendable, Hashable, CustomStringConvertible {
  public let did: String
  public let kind: PayMarkKind

  public init(did: String, kind: PayMarkKind) {
    self.did = did
    self.kind = kind
  }

  /// The kind only: a DID stays out of every log line.
  public var description: String { "PayMark(kind=\(kind.rawValue))" }
}

/// The socket that carries the mark of a DID: the main one, or the one of the mailbox that owns the
/// DID. A mailbox's DID, and its peers', never go on the main socket.
public enum MarkSocket: Sendable, Hashable {
  case main
  case mailbox(String)
  /// Nobody can say which socket owns the DID: the chat is gone, the mailbox is closed, or the
  /// lookup failed. Such a mark is not put on any socket.
  case unknown
}

/// An invite of ours that can still be answered: its DID, the last instant somebody may write to it
/// and when it was made, in milliseconds since 1970.
public struct OpenInvite: Sendable, Equatable, CustomStringConvertible {
  public let did: String
  public let until: Int64
  public let made: Int64

  public init(did: String, until: Int64, made: Int64 = 0) {
    self.did = did
    self.until = until
    self.made = made
  }

  /// No DID, so that none ends in a log line.
  public var description: String { "OpenInvite" }
}

/// How a request to fund ended.
public enum PayFundResult: Sendable, Equatable {
  /// Every mark stands: set now, or set before.
  case funded
  /// The wallet has no token left for this month, so the sender cannot pay for the mark.
  case noToken
  /// The mediator could not take the frame now: no session with `pay/1`, a timeout or a store
  /// error. A later try may work.
  case unavailable
}

/// A send the mediator refused for want of a mark this account has no token to pay for: the
/// screen that sent it opens the paywall.
public struct PaymentRequiredError: Error {
  public init() {}
}

/// The send paths' way to answer a `payment_required` NACK: put the marks on the DIDs the frame
/// was refused for, then send the frame again. Whistle accounts never call it.
///
/// The NACK says the mediator holds no mark for them, whatever the wallet remembers, so the
/// request forgets what it knew of these marks first. `required` marks decide the result; an
/// `optional` one is put on when the wallet still has a token for it and never makes the result
/// worse.
public protocol PayFunding: Sendable {
  func fund(required: [PayMark], optional: [PayMark]) async -> PayFundResult

  /// The same on `socket`, the one the NACK arrived on, instead of the one a lookup of the DIDs
  /// names: a frame that outlives its chat or member rows has no row to look up.
  func fund(required: [PayMark], optional: [PayMark], on socket: MarkSocket) async -> PayFundResult

  /// Puts `marks` on, but only those the wallet holds no mark for: unlike `fund`, it does not
  /// forget what it knows first, so a DID that is marked already costs no token. The result says
  /// whether every mark stands.
  func fundIfMissing(_ marks: [PayMark]) async -> PayFundResult

  /// The same on `socket`, for a DID no lookup knows: a linked device's own.
  func fundIfMissing(_ marks: [PayMark], on socket: MarkSocket) async -> PayFundResult

  /// Puts an `in` mark on the DID of each of `invites`, so that a free account can answer them, for
  /// every month they are open in. Costs one token for a DID and month, none for one that is marked,
  /// and leaves the last quarter of the month's tokens to the chats. In the hours after a batch only the
  /// one made just now is marked: a person may be showing it, and the others wait with the chats. No
  /// failure is told: the next call tries again. No renewal takes these marks over until `keepInviteMark` says the invite became a
  /// chat.
  func fundInvites(_ invites: [OpenInvite]) async

  /// The invite of `did` became a chat: its mark renews with the others from now on.
  func keepInviteMark(of did: String) async

  /// Forgets every mark that names one of `dids`, in every month, so that no renewal puts it
  /// anywhere: the chat or the membership they belonged to is gone.
  func forgetMarks(of dids: [String]) async
}

extension PayFunding {
  public func fund(required: [PayMark], optional: [PayMark], on socket: MarkSocket) async
    -> PayFundResult
  {
    await fund(required: required, optional: optional)
  }

  public func fundInvites(_ invites: [OpenInvite]) async {}

  public func keepInviteMark(of did: String) async {}

  public func forgetMarks(of dids: [String]) async {}

  public func fundIfMissing(_ marks: [PayMark]) async -> PayFundResult {
    await fund(required: marks, optional: [])
  }

  public func fundIfMissing(_ marks: [PayMark], on socket: MarkSocket) async -> PayFundResult {
    await fundIfMissing(marks)
  }

  public func fund(_ marks: [PayMark]) async -> PayFundResult {
    await fund(required: marks, optional: [])
  }
}
