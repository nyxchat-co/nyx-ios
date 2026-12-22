import NyxDomain

/// The two queues of the transfer layer (`docs/protocols/attachments.md`, "On the device"): the
/// main account's, which the platform's transfer jobs run, and the whistle threads', which run in
/// the foreground only (`WhistleTransferDriver`). A message is in the lane of its conversation: a
/// whistle thread's items are never read by a pass of the main lane, so no job, notification or
/// main-socket wait is made for them, and the main account's items are never read by the whistle
/// lane.
public enum TransferLane: Sendable, Hashable, CaseIterable {
  case main
  case whistle

  /// The lane of a conversation of `type`; a conversation whose type is unknown is the main lane's.
  /// A chat that has a mailbox of the maximum anonymity mode (`mailbox`) is in the whistle lane
  /// too: its blobs go on the mailbox's own link and isolation, never the main account's.
  public static func of(_ type: ConversationType?, mailbox: Bool = false) -> TransferLane {
    type == .whistle || mailbox ? .whistle : .main
  }
}
