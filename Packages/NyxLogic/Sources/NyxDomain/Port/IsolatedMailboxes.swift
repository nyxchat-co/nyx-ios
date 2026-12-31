/// Which chats speak from a mailbox of their own. At Maximum what such a chat owes leaves on that
/// mailbox only for something of that mailbox: what the person does in the chat, a frame or a session
/// that arrived on it, or its link authenticating. No pass of the main connection and nothing of
/// another chat writes to it, so the mediator never sees several mailboxes written at once.
public protocol IsolatedMailboxes: Sendable {
  /// Whether `ourDid` is a mailbox, of a chat or of a link pair, while the mode is on.
  func isIsolated(_ ourDid: String) async -> Bool

  /// Our DID in the direct chat or group `conversationId` when it is isolated, or nil.
  func isolatedDid(ofConversation conversationId: String) async throws -> String?
}

/// No chat has a mailbox of its own.
public struct NoIsolatedMailboxes: IsolatedMailboxes {
  public init() {}

  public func isIsolated(_ ourDid: String) async -> Bool { false }

  public func isolatedDid(ofConversation conversationId: String) async throws -> String? { nil }
}

/// Set around a send that the person did not ask for: with the mailbox's link down nothing wakes
/// it, and the frame is left for when it is up.
public enum NoMailboxDial {
  @TaskLocal public static var active = false
}

/// Set around the sends of one act on several chats, and around the release of a scheduled message:
/// a chat whose account must not be seen together with another takes its attachments' turn instead
/// of starting at once.
public enum SendsInTurn {
  @TaskLocal public static var active = false
}

/// Set around work the person did not ask for, to what caused it: a frame or a session that arrived,
/// or a link that authenticated. Only the mailbox it came from may then be written, and only while
/// its link is up: none is dialled. What has nowhere to go stays queued for that mailbox's next link.
public struct MailboxReach: Sendable {
  /// The mailbox the cause came from; nil when it came from none, such as the main connection.
  public let mailbox: String?

  public init(mailbox: String?) {
    self.mailbox = mailbox
  }

  /// Nil while nothing but the person's own act, or a pass gated by its own rules, is at work.
  @TaskLocal public static var current: MailboxReach?

  /// Whether the work in hand may write the mailbox `did`.
  public static func allows(_ did: String) -> Bool {
    guard let reach = current else { return true }
    return reach.mailbox.map { $0.utf8.elementsEqual(did.utf8) } ?? false
  }
}
