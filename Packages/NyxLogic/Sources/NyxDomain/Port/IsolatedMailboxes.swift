/// Which chats speak from a mailbox of their own. At Maximum what such a chat owes leaves on that
/// mailbox only behind a frame of the same chat, or once its own link is up: no pass of the main
/// connection, of another chat or of a new session writes to it, so the mediator never sees several
/// mailboxes written at once.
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
