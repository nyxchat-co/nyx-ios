import NyxFoundation

/// The newest reaction held on the messages of a conversation, as the chat list previews it.
/// Its description names nothing.
public struct ConversationReaction: Sendable, Hashable, CustomStringConvertible {
  public var reactorDid: String
  public var emoji: String
  public var at: Int64

  public init(reactorDid: String, emoji: String, at: Int64) {
    self.reactorDid = reactorDid
    self.emoji = emoji
    self.at = at
  }

  public var description: String { "ConversationReaction(redacted)" }
}

/// A conversation of the app: a direct chat, a group, a whistle thread or the note to self.
///
/// A `noteToSelf` conversation is the one chat that has no peer: an account has at most one
/// (`MessageRepository.getOrCreateNoteToSelf()`), its only participant is us, and its id is random
/// like any local conversation's, so no peer can name it.
public struct Conversation: Sendable, Hashable {
  public var id: String
  public var name: String?
  public var participants: [Participant]
  public var lastMessage: Message?
  public var unreadCount: Int
  /// A message that mentions us is among the unread ones, so the list marks the chat with `@`. Read
  /// with `unreadCount`: it counts only while that is above zero.
  public var unreadMention: Bool
  public var isPinned: Bool
  /// When the mute ends, in milliseconds since 1970: nil while not muted, `Int64.max` for always.
  public var mutedUntil: Int64?
  public var createdAt: Int64
  public var updatedAt: Int64
  public var type: ConversationType
  public var status: ConversationStatus
  public var avatarUrl: String?
  /// Directory id of the organisation behind a `whistle` conversation.
  public var orgId: String?
  /// The lifetime in seconds new messages of the chat are given, 0 for none.
  public var disappearSecs: Int
  /// The revision of the chat's timer; a timer replaces the stored one only with a higher one.
  public var disappearRev: Int64
  /// The revision of the peer's name in a direct chat, or of the group's name; 0 until one arrives
  /// or is set.
  public var nameRev: Int64
  /// The revision of the peer's picture in a direct chat; 0 until one arrives.
  public var avatarRev: Int64
  /// Whether the chat holds a picture of the peer's, in a direct chat.
  public var hasAvatar: Bool
  /// Whether our own picture goes to the peer of this direct chat.
  public var shareAvatar: Bool

  /// The reference of the picture a direct chat is drawn with (`contactAvatar`), or of the one a
  /// group's creator set; nil when there is none or the chat is another kind.
  public var pictureRef: AttachmentImageRef? {
    switch type {
    case .direct:
      .contactAvatar(
        of: id, localRev: localPictureRev, hasAvatar: hasAvatar, avatarRev: avatarRev)
    case .group: hasAvatar ? .avatar(of: id, rev: avatarRev) : nil
    default: nil
    }
  }
  /// How the contact was verified (a method name), nil while it is not.
  public var verifiedVia: String?
  /// When the contact was verified (milliseconds), nil while it is not.
  public var verifiedAt: Int64?
  /// How the chat's scan handshake reached this device, nil for a chat that did not start from one.
  public var scanIntake: String?
  /// The nonce of the scan the chat started from, nil for a chat that did not start from one.
  public var scanNonce: String?
  /// The secret the two ends of this direct chat share, in unpadded base64url; nil for a chat
  /// without one. Never shown and never logged.
  public var pairSecret: String?
  /// Left out of every list and count until the secret code reveals it
  /// (`HiddenCodeRepository`).
  public var isHidden: Bool
  /// The user marked it unread by hand, so the list shows a dot while it has no unread message.
  public var markedUnread: Bool
  /// The user blocked the contact of this direct chat.
  public var blocked: Bool
  /// Moved out of the main list into the archive; it stays there when a message arrives.
  public var isArchived: Bool
  /// The text left in the composer, nil while there is none. It stays on the phone.
  public var draftText: String?
  /// The local id of the message the draft replies to.
  public var draftReplyToId: String?
  /// When the draft was written (milliseconds), nil while there is no draft.
  public var draftAt: Int64?
  /// The newest reaction on the chat's messages when it is newer than `lastMessage`, nil otherwise.
  public var lastReaction: ConversationReaction?
  /// The newest call with the contact of a direct chat when it is newer than everything the list
  /// would preview, nil otherwise. `listing(lastCall:)` sets it.
  public var lastCall: CallLogEntry?
  /// What the user calls the other person of a direct chat, kept on the contact and read with the
  /// chat; nil when they gave none.
  public var nickname: String?
  /// The revision of the picture the user put on the other person of a direct chat, read with
  /// `nickname`; nil while there is none.
  public var localPictureRev: Int64?
  /// What the user calls the members of a group who are contacts of theirs, by group DID. The lists
  /// of conversations fill it. It stays on this phone.
  public var memberNicknames: [String: String]

  public init(
    id: String,
    name: String?,
    participants: [Participant],
    lastMessage: Message?,
    unreadCount: Int,
    isPinned: Bool,
    mutedUntil: Int64? = nil,
    createdAt: Int64,
    updatedAt: Int64,
    type: ConversationType,
    status: ConversationStatus,
    avatarUrl: String?,
    orgId: String? = nil,
    disappearSecs: Int = 0,
    disappearRev: Int64 = 0,
    nameRev: Int64 = 0,
    avatarRev: Int64 = 0,
    hasAvatar: Bool = false,
    shareAvatar: Bool = true,
    verifiedVia: String? = nil,
    verifiedAt: Int64? = nil,
    scanIntake: String? = nil,
    scanNonce: String? = nil,
    pairSecret: String? = nil,
    isHidden: Bool = false,
    markedUnread: Bool = false,
    blocked: Bool = false,
    isArchived: Bool = false,
    draftText: String? = nil,
    draftReplyToId: String? = nil,
    draftAt: Int64? = nil,
    unreadMention: Bool = false,
    lastReaction: ConversationReaction? = nil,
    nickname: String? = nil,
    memberNicknames: [String: String] = [:]
  ) {
    self.id = id
    self.name = name
    self.participants = participants
    self.lastMessage = lastMessage
    self.unreadCount = unreadCount
    self.unreadMention = unreadMention
    self.isPinned = isPinned
    self.mutedUntil = mutedUntil
    self.createdAt = createdAt
    self.updatedAt = updatedAt
    self.type = type
    self.status = status
    self.avatarUrl = avatarUrl
    self.orgId = orgId
    self.disappearSecs = disappearSecs
    self.disappearRev = disappearRev
    self.nameRev = nameRev
    self.avatarRev = avatarRev
    self.hasAvatar = hasAvatar
    self.shareAvatar = shareAvatar
    self.verifiedVia = verifiedVia
    self.verifiedAt = verifiedAt
    self.scanIntake = scanIntake
    self.scanNonce = scanNonce
    self.pairSecret = pairSecret
    self.isHidden = isHidden
    self.markedUnread = markedUnread
    self.blocked = blocked
    self.isArchived = isArchived
    self.draftText = draftText
    self.draftReplyToId = draftReplyToId
    self.draftAt = draftAt
    self.lastReaction = lastReaction
    self.nickname = nickname
    self.memberNicknames = memberNicknames
  }

  /// What the user calls the person `did` names in this conversation, nil when they gave no
  /// nickname and for ourselves.
  public func nicknameOf(_ did: String) -> String? {
    guard let nickname, let other = getOtherParticipant(), other.userId.isSameText(as: did) else {
      return memberNicknames[did]
    }
    return nickname
  }

  /// This conversation as the chat list shows it given the call log's newest call with it: a
  /// direct chat whose call is newer than its last message and reaction previews the call and
  /// sorts by its time.
  public func listing(lastCall call: CallLogEntry?) -> Conversation {
    guard type == .direct, let call,
      call.createdAt > max(lastMessage?.timestamp ?? 0, lastReaction?.at ?? 0)
    else { return self }
    var listed = self
    listed.lastCall = call
    listed.updatedAt = max(updatedAt, call.createdAt)
    return listed
  }

  /// The name the conversation is shown under.
  ///
  /// - A direct chat: the other participant's name, or `Unknown`.
  /// - A group: its name, or the names of up to three other participants, joined by `, `.
  /// - A whistle: its name (the organisation's), or the other participant's, or `Unknown`.
  public var displayName: String {
    switch type {
    case .direct:
      return peerName ?? "Unknown"
    case .group:
      return name
        ?? participants.filter { !$0.isCurrentUser }.prefix(3)
        .map { memberNicknames[$0.userId] ?? $0.displayName }
        .joined(separator: ", ")
    case .whistle:
      return name ?? participants.first { !$0.isCurrentUser }?.displayName ?? "Unknown"
    // Has no name of its own: screens show their localized "Note to self" title
    case .noteToSelf:
      return name ?? ""
    }
  }

  /// The name the user sees for the other person of a direct chat: the nickname, else the name
  /// they chose.
  public var peerName: String? { nickname ?? getOtherParticipant()?.displayName }

  /// Whether this is the account's note to self: local only, nothing in it is ever sent.
  public var isNoteToSelf: Bool { type == .noteToSelf }

  /// Whether a mute is running at `now`, in milliseconds since 1970. A mute that ran out needs no
  /// write: it is read as over.
  public func isMuted(at now: Int64) -> Bool {
    mutedUntil.map { $0 > now } ?? false
  }

  /// Whether a mute is running now.
  public var isMuted: Bool { isMuted(at: SystemClock().currentTimeMillis) }

  /// Whether the conversation has unread messages, or was marked unread by hand.
  public var hasUnreadMessages: Bool { unreadCount > 0 || markedUnread }

  /// Whether the list shows the mention mark: a mention is unread and something is still unread.
  public var showsMentionMark: Bool { unreadMention && unreadCount > 0 }

  /// The other participant of a direct conversation; nil in any other.
  public func getOtherParticipant() -> Participant? {
    type == .direct ? participants.first { !$0.isCurrentUser } : nil
  }

  /// Where the scanner's side of a connection stands as of `now`, in milliseconds since 1970, or
  /// nil for any other conversation: a direct conversation that is still `pending` is waiting for
  /// the inviter's INVITE-ACCEPT.
  ///
  /// `PendingConnectionState.expired` once `AppConstants.Invite.pendingRequestTTL` has passed since
  /// the row was created: the inviter can accept no INVITE that old, so no accept is expected
  /// any more. The state is only a label. An accept that does arrive late still turns the row
  /// active, because the accept handler has no age check on purpose
  /// (`ProcessInviteAcceptUseCase`), and the row leaves this state with it.
  public func pendingConnectionState(now: Int64) -> PendingConnectionState? {
    guard type == .direct, status == .pending else { return nil }
    return now - createdAt > AppConstants.Invite.pendingRequestTTL.wholeMilliseconds
      ? .expired : .waiting
  }
}

extension Conversation: CustomStringConvertible {
  /// Names nothing: a conversation holds names, DIDs and the draft.
  public var description: String { "Conversation(redacted)" }
}

extension Conversation {
  /// The id of the stand-in row the chat list pins before the note to self exists. Not a stored id.
  public static let noteToSelfStandInId = ""

  /// The `userId` of our participant in the note to self. Not a DID: nothing is packed or addressed
  /// in that conversation, so no DID is ever made for it, and no mediator hears of it.
  public static let noteToSelfUserId = "note-to-self-me"

  /// The chat id a `sync` item names the note to self by. Each device made its own row under its own
  /// id, so the item names the conversation by this and the receiving device files it in its own
  /// note.
  public static let noteToSelfSyncId = "note-to-self"

  /// A note to self under `id`: an empty `active` row at `updatedAt`. The stored one is made on the
  /// first open; until then the chat list pins one under `noteToSelfStandInId`.
  public static func noteToSelf(id: String = noteToSelfStandInId, updatedAt: Int64 = 0)
    -> Conversation
  {
    Conversation(
      id: id, name: nil,
      participants: [
        Participant(
          userId: noteToSelfUserId, displayName: "", avatarUrl: nil, role: .owner,
          joinedAt: updatedAt, isCurrentUser: true)
      ],
      lastMessage: nil, unreadCount: 0, isPinned: true, createdAt: updatedAt,
      updatedAt: updatedAt, type: .noteToSelf, status: .active, avatarUrl: nil)
  }
}

/// The state of a connection this device asked for and the other person has not accepted:
/// `Conversation.pendingConnectionState(now:)`.
public enum PendingConnectionState: Sendable, Hashable, CaseIterable {
  /// The other person can still accept.
  case waiting
  /// The other person can no longer accept.
  case expired
}

/// Type of conversation. The raw value is the Kotlin name, which nyx-android stores.
public enum ConversationType: String, Sendable, Hashable, CaseIterable {
  /// A one-on-one chat with a person.
  case direct = "DIRECT"
  /// A group chat.
  case group = "GROUP"
  /// A chat with an organisation (news outlets, NGOs and the like).
  case whistle = "WHISTLE"
  /// The account's own notes: stored here, never sent anywhere.
  case noteToSelf = "NOTE_TO_SELF"
}

/// Status of conversation. The raw value is the Kotlin name, which nyx-android stores.
public enum ConversationStatus: String, Sendable, Hashable, CaseIterable {
  /// An invitation was sent and not accepted yet.
  case pending = "PENDING"
  /// The conversation is active and visible.
  case active = "ACTIVE"
  /// A whistle closed by either side, or a group left or removed from: the history stays readable
  /// and sending is off.
  case closed = "CLOSED"
}

/// A participant in a conversation.
public struct Participant: Sendable, Hashable {
  public var userId: String
  public var displayName: String
  public var avatarUrl: String?
  public var role: ParticipantRole
  public var joinedAt: Int64
  public var isCurrentUser: Bool
  /// The DID the contact of a direct chat had before its last move (`did-rebind`), and when it moved
  /// (epoch ms). Its device may be restored from a backup older than the move, and then speaks as
  /// this DID again.
  public var formerDid: String?
  public var formerUntil: Int64?

  public init(
    userId: String,
    displayName: String,
    avatarUrl: String?,
    role: ParticipantRole,
    joinedAt: Int64,
    isCurrentUser: Bool,
    formerDid: String? = nil,
    formerUntil: Int64? = nil
  ) {
    self.userId = userId
    self.displayName = displayName
    self.avatarUrl = avatarUrl
    self.role = role
    self.joinedAt = joinedAt
    self.isCurrentUser = isCurrentUser
    self.formerDid = formerDid
    self.formerUntil = formerUntil
  }
}

/// Role of a participant in a conversation. The raw value is the Kotlin name, which nyx-android
/// stores.
public enum ParticipantRole: String, Sendable, Hashable, CaseIterable {
  case owner = "OWNER"
  case admin = "ADMIN"
  case member = "MEMBER"
}

extension Array where Element == Conversation {
  /// Pinned chats first, then the most recent activity first (the last message, or the last call
  /// when that is newer); chats of equal standing keep their order.
  public func byActivity() -> [Conversation] {
    stableSorted { lhs, rhs in
      if lhs.isPinned != rhs.isPinned { return lhs.isPinned }
      return lhs.updatedAt > rhs.updatedAt
    }
  }
}
