/// Where a control frame's proven sender stands: the conversation it files under and the DID this
/// device speaks as there.
///
/// Navia's unpack returns a frame only when `from` is the DID of the key that authcrypted it, so
/// the sender is proven before a handler runs; what is left for the handler is to make that DID a
/// party of exactly one conversation. `resolve(_:)` does it with
/// `MessageRepository.conversation(ofSender:groups:)`, the lookup of the receipt handlers: a
/// pairwise DID on a direct conversation, otherwise a member's group DID in the member table
/// (which never resolves our own, and drops a member who left).
public final class ControlFrameSender: Sendable {
  /// A resolved sender: the `conversation` it belongs to and `ourDid`, our DID in it. The
  /// description names the type only, as the conversation names its participants.
  public struct Resolved: Sendable, CustomStringConvertible {
    public let conversation: Conversation
    public let ourDid: String

    public var description: String { "Resolved(type=\(conversation.type))" }
  }

  private let messageRepository: any MessageRepository
  private let groupRepository: any GroupRepository

  public init(messageRepository: any MessageRepository, groupRepository: any GroupRepository) {
    self.messageRepository = messageRepository
    self.groupRepository = groupRepository
  }

  /// The conversation `from` is a party of, when it is a direct or a group one and `from` is not
  /// our own DID in it; nil otherwise. A whistle thread, a note, a DID no conversation knows and a
  /// DID with no DID of ours opposite it all resolve to nil, so no control frame reaches them.
  public func resolve(_ from: String) async throws -> Resolved? {
    guard
      let conversation = try await messageRepository.conversation(
        ofSender: from, groups: groupRepository),
      conversation.type == .direct || conversation.type == .group,
      let ourDid = try await groupRepository.ourDid(in: conversation), !ourDid.isSameText(as: from)
    else { return nil }
    return Resolved(conversation: conversation, ourDid: ourDid)
  }
}
