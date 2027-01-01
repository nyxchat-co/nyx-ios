import NyxDomain
import NyxPersistence

/// `WhistleThreads` over the conversation store: the thread the blob lane of a whistle account
/// reads at each request. The store is reached through a closure, called at each read: it belongs
/// to the signed-in session, which the app lock ends.
public struct WhistleThreadsImpl: WhistleThreads {
  private let conversationStore: @Sendable () throws -> ConversationStore
  private let mailboxStore: (@Sendable () throws -> MailboxStore)?

  /// With `mailboxStore`, a chat that has a mailbox is a thread too: its blobs go on the mailbox's
  /// own link, to the peer, and the thread's `whistleDid` is that mailbox's DID. On a linked device
  /// it is not the chat's own participant, which is the main device's.
  public init(
    conversationStore: @escaping @Sendable () throws -> ConversationStore,
    mailboxStore: (@Sendable () throws -> MailboxStore)? = nil
  ) {
    self.conversationStore = conversationStore
    self.mailboxStore = mailboxStore
  }

  public func thread(conversationId: String) async throws -> WhistleThread? {
    guard let entity = try await conversationStore().getConversationById(conversationId) else {
      return nil
    }
    let isMailbox = !KotlinText.equals(entity.type, ConversationType.whistle.rawValue)
    var mailbox: String?
    if isMailbox {
      guard let mailboxStore,
        let running = try await mailboxStore().runningMailbox(conversation: conversationId)
      else { return nil }
      mailbox = running
    }
    let conversation = ConversationMapper.toDomainModel(entity)
    guard let own = conversation.participants.first(where: \.isCurrentUser)?.userId,
      !KotlinText.isBlank(own)
    else { return nil }
    let other = conversation.participants.first(where: { !$0.isCurrentUser })?.userId
    let organisation = other.flatMap {
      KotlinText.isBlank($0) || KotlinText.equals($0, own) ? nil : $0
    }
    return WhistleThread(
      whistleDid: mailbox ?? own, organisation: organisation,
      isOpen: !KotlinText.equals(entity.status, ConversationStatus.closed.rawValue),
      isMailbox: isMailbox)
  }
}
