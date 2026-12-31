import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol

/// `RecentContactsRepository` over the conversations of the encrypted database: the port of
/// nyx-android's `data/repository/RecentContactsRepositoryImpl.kt`, which derives the recent
/// contacts and the people search from the conversations' participants.
///
/// Both streams follow `ConversationStore.getVisibleConversations()`: each yields its list once at the
/// start and again after every change to the conversations, until the reader stops reading, and
/// ends with the error a read throws.
///
/// A conversation's participants are read with `ConversationMapper`, and one whose column does not
/// read adds nobody (`docs/parity.md`). Ids compare and names match, sort and lowercase by Kotlin's
/// rules, on UTF-16 code units (`KotlinText`, `AndroidText.lowercase(_:)`).
public final class RecentContactsRepositoryImpl: RecentContactsRepository {
  private let conversationStore: ConversationStore
  private let clock: any NyxClock
  private let groupMemberStore: GroupMemberStore

  /// `clock` is the "now" a conversation's stored time is held back to.
  public init(
    conversationStore: ConversationStore, groupMemberStore: GroupMemberStore,
    clock: any NyxClock = SystemClock()
  ) {
    self.conversationStore = conversationStore
    self.clock = clock
    self.groupMemberStore = groupMemberStore
  }

  /// The other participant of each direct conversation, contacted at the conversation's
  /// timestamp, in any status: once per user id, where they first stand in the conversations'
  /// order, then the most recently contacted first, at most `limit`. Avatars are left out; they
  /// are drawn on the device.
  ///
  /// The stream ends with `NegativeLimitError` when `limit` is negative, where Kotlin's `take`
  /// throws `IllegalArgumentException`.
  public func getRecentContacts(limit: Int) -> AsyncThrowingStream<[RecentContact], any Error> {
    mapStream(conversationStore.getVisibleConversationsWithNicknames()) { rows in
      var recentContacts: [RecentContact] = []

      for (conversation, local) in rows.map({ ($0.record, $0.local) })
      where KotlinText.equals(conversation.type, ConversationType.direct.rawValue) {
        let participants = ConversationMapper.toDomainModel(conversation).participants

        // The other participant, not the current user
        if let otherParticipant = participants.first(where: { !$0.isCurrentUser }) {
          recentContacts.append(
            RecentContact(
              userId: otherParticipant.userId,
              conversationId: conversation.id,
              displayName: local.nickname ?? otherParticipant.displayName,
              avatarUrl: nil,
              lastContactedAt: conversation.timestamp,
              picture: ConversationMapper.toDomainModel(conversation, local: local).pictureRef))
        }
      }

      // Swift's sort is stable, as Kotlin's sortedByDescending is.
      return try Self.take(
        Self.distinctByUserId(recentContacts).sorted { $0.lastContactedAt > $1.lastContactedAt },
        limit)
    }
  }

  /// Sets the timestamp of the direct conversation that has `userId` as a participant to
  /// `contactedAt`; does nothing when there is none, since a new conversation is made by sending.
  ///
  /// Matched on the participants' `userId`, not on a substring of the serialized participants:
  /// that JSON also holds peer-supplied display names, so a `LIKE` hit can be somebody else's chat.
  public func recordContactInteraction(userId: String, contactedAt: Int64) async throws {
    let existingConversation = ConversationMapper.firstWithParticipant(
      try await conversationStore.findDirectConversationCandidates(userId), userId)

    if let existingConversation {
      try await conversationStore.updateTimestamp(
        conversationId: existingConversation.id, timestamp: contactedAt,
        now: clock.currentTimeMillis)
    }
  }

  /// Every participant but the current user, of any conversation, whose name contains `query`
  /// whatever its case (`KotlinText.containsIgnoringCase(_:_:)`), contacted at the conversation's
  /// timestamp: once per user id, where they first stand, then ordered by their lowercased name,
  /// code unit by code unit, at most `limit`.
  ///
  /// A blank `query`, by Kotlin's `isBlank`, gives one empty list and the end, without a read.
  /// The stream ends with `NegativeLimitError` when `limit` is negative.
  public func searchPeople(query: String, limit: Int) -> AsyncThrowingStream<
    [RecentContact], any Error
  > {
    if AndroidText.isBlank(query) {
      return AsyncThrowingStream { continuation in
        continuation.yield([])
        continuation.finish()
      }
    }

    // The people the user has actually talked to, as the recent contacts are
    return mapStreamAsync(conversationStore.getVisibleConversationsWithNicknames()) {
      [conversationStore, groupMemberStore] rows in
      let matches = SearchText.matcher(for: query)
      var matchingContacts: [RecentContact] = []
      // Read once a group has a match, so a person found in it looks as in its member list
      var contacts: [String: KnownContact]?

      // Direct and group conversations alike
      for (conversation, local) in rows.map({ ($0.record, $0.local) }) {
        let participants = ConversationMapper.toDomainModel(conversation).participants
        let isDirect = KotlinText.equals(conversation.type, ConversationType.direct.rawValue)
        var firstDids: [String: String]?
        // A nickname belongs to the one other person of a direct chat
        let nicknameHere =
          KotlinText.equals(conversation.type, ConversationType.direct.rawValue)
          ? local.nickname : nil
        for participant in participants
        where !participant.isCurrentUser
          && (matches(participant.displayName) || nicknameHere.map(matches) == true)
        {
          var userId = participant.userId
          var seed = conversation.id
          var name = nicknameHere ?? participant.displayName
          var picture =
            isDirect
            ? ConversationMapper.toDomainModel(conversation, local: local).pictureRef : nil
          if !isDirect {
            if contacts == nil { contacts = try await conversationStore.getMemberContacts() }
            if let contact = contacts?[participant.userId] {
              // The DID of their chat, which a tap opens
              userId = contact.pairwiseDid
              seed = contact.chatId
              picture = contact.picture
              name = contact.nickname ?? name
            } else {
              if firstDids == nil {
                firstDids = try await groupMemberStore.firstDids(groupId: conversation.id)
              }
              seed = firstDids?[participant.userId] ?? participant.userId
            }
          }
          matchingContacts.append(
            RecentContact(
              userId: userId,
              conversationId: seed,
              displayName: name,
              avatarUrl: nil,
              lastContactedAt: conversation.timestamp,
              picture: picture))
        }
      }

      let sorted = Self.distinctBySeed(Self.distinctByUserId(matchingContacts))
        .map { (contact: $0, key: AndroidText.lowercase($0.displayName)) }
        .sorted { KotlinText.precedes($0.key, $1.key) }
        .map(\.contact)
      return try Self.take(sorted, limit)
    }
  }

  /// Kotlin's `distinctBy { it.userId }`: each user id once, where it first stands, compared code
  /// unit by code unit.
  private static func distinctByUserId(_ contacts: [RecentContact]) -> [RecentContact] {
    var seen = Set<CodeUnitKey>()
    return contacts.filter { seen.insert(CodeUnitKey($0.userId)).inserted }
  }

  /// Each avatar seed once, where it first stands: the same chat reached by a pairwise and by a
  /// group DID is one person.
  private static func distinctBySeed(_ contacts: [RecentContact]) -> [RecentContact] {
    var seen = Set<CodeUnitKey>()
    return contacts.filter { seen.insert(CodeUnitKey($0.conversationId)).inserted }
  }

  /// Kotlin's `take(limit)`: the first `limit` contacts, all of them when there are fewer.
  ///
  /// - Throws: `NegativeLimitError` when `limit` is negative, as Kotlin's `take` throws.
  private static func take(_ contacts: [RecentContact], _ limit: Int) throws -> [RecentContact] {
    guard limit >= 0 else { throw NegativeLimitError(limit: limit) }
    return Array(contacts.prefix(limit))
  }
}

/// A negative number of contacts was asked for: Kotlin's `IllegalArgumentException` of `take`,
/// with its message.
public struct NegativeLimitError: Error, Sendable, Hashable, CustomStringConvertible {
  /// The number asked for.
  public let limit: Int

  public init(limit: Int) {
    self.limit = limit
  }

  public var description: String { "Requested element count \(limit) is less than zero." }
}
