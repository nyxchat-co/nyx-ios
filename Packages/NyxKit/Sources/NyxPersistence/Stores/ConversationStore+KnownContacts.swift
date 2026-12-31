import GRDB
import NyxDomain

/// The contact of a direct chat as this phone shows them: the id of the chat, which colours a
/// generated avatar, their DID in it, the picture they are drawn with and the nickname the user
/// gave them.
///
/// The contact of a hidden chat is never one: outside its own screens nothing may tell that the
/// chat exists.
public struct KnownContact: Sendable, Hashable, CustomStringConvertible {
  public var chatId: String
  public var pairwiseDid: String
  public var picture: AttachmentImageRef?
  public var nickname: String?

  public init(
    chatId: String, pairwiseDid: String, picture: AttachmentImageRef? = nil, nickname: String? = nil
  ) {
    self.chatId = chatId
    self.pairwiseDid = pairwiseDid
    self.picture = picture
    self.nickname = nickname
  }

  public var description: String { "KnownContact(redacted)" }
}

extension ConversationStore {
  /// The contact of every direct chat that is not hidden, by their pairwise DID.
  public func observeKnownContacts() -> AsyncThrowingStream<[String: KnownContact], any Error> {
    database.observe(Self.knownContacts)
  }

  /// `observeKnownContacts()` as it stands now.
  public func getKnownContacts() async throws -> [String: KnownContact] {
    try await database.read(Self.knownContacts)
  }

  /// The contact behind each group DID that an invite, one we sent or one we accepted, tied to a
  /// pairwise DID, across every group. Nothing else links a member to a contact, so nothing else is
  /// guessed.
  public func observeMemberContacts() -> AsyncThrowingStream<[String: KnownContact], any Error> {
    database.observe(Self.memberContacts)
  }

  /// `observeMemberContacts()` as it stands now.
  public func getMemberContacts() async throws -> [String: KnownContact] {
    try await database.read(Self.memberContacts)
  }

  private static func memberContacts(_ db: Database) throws -> [String: KnownContact] {
    let contacts = try knownContacts(db)
    let links = try Row.fetchAll(
      db,
      sql: """
        SELECT accepter_group_did AS groupDid, invitee_pairwise_did AS pairwiseDid \
        FROM group_invites WHERE accepter_group_did IS NOT NULL \
        UNION SELECT inviter_group_did AS groupDid, inviter_pairwise_did AS pairwiseDid \
        FROM incoming_group_invites WHERE status = 'ACCEPTED'
        """)
    var members: [String: KnownContact] = [:]
    for link in links {
      if let contact = contacts[link["pairwiseDid"]] { members[link["groupDid"]] = contact }
    }
    return members
  }

  private static func knownContacts(_ db: Database) throws -> [String: KnownContact] {
    let rows = try Row.fetchAll(
      db,
      sql: """
        SELECT conversations.id, conversations.participants, conversations.has_avatar, \
        conversations.avatar_rev, contacts.nickname, contact_pictures.rev AS picture_rev \
        FROM conversations LEFT JOIN contacts ON contacts.id = conversations.id \
        LEFT JOIN contact_pictures ON contact_pictures.conversation_id = conversations.id \
        WHERE conversations.type = 'DIRECT' AND conversations.is_hidden = 0
        """)
    var contacts: [String: KnownContact] = [:]
    for row in rows {
      let chatId: String = row["id"]
      for did in ConversationMapper.peerIds(row["participants"]) {
        contacts[did] = KnownContact(
          chatId: chatId, pairwiseDid: did,
          picture: .contactAvatar(
            of: chatId, localRev: row["picture_rev"], hasAvatar: row["has_avatar"],
            avatarRev: row["avatar_rev"]),
          nickname: row["nickname"])
      }
    }
    return contacts
  }
}
