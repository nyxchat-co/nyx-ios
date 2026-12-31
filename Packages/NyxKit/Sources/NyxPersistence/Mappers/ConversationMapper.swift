import NyxDomain
import NyxFoundation
import NyxProtocol

/// Converts between `ConversationRecord` and the domain's `Conversation`: nyx-android's
/// `ConversationMapper`, with the
/// participants as a JSON array on the row and the enum columns as Kotlin names.
///
/// **The participants column** holds the text Gson writes on Android for the participants
/// (`serializeParticipants(_:)`): one object per participant with `userId`, `displayName`,
/// `avatarUrl` (left out when nil), `role`, `joinedAt` and `isCurrentUser`, in that order, no
/// whitespace, strings escaped as Gson's default writer escapes them (its HTML-safe escapes
/// included). It is read back as Gson reads it into the same fields: a missing or `null`
/// `avatarUrl` is nil, a missing or `null` `joinedAt` is 0 and `isCurrentUser` false, unknown
/// members are skipped; text that does not read, a missing `userId`, `displayName` or `role`, or
/// a role this build does not know reads as no participants at all. `docs/parity.md` lists what
/// Gson's reader takes that this one does not.
public enum ConversationMapper {
  private static let log = NyxLog(.persistence)

  /// The conversation `entity` holds, with `lastMessage`, which is not on the row: the message
  /// queries give it. `createdAt` and `updatedAt` are both the row's timestamp, and only a whistle
  /// has an avatar, its logo on the mediator origin; direct and group avatars are drawn locally.
  public static func toDomainModel(
    _ entity: ConversationRecord, lastMessage: Message? = nil,
    lastReaction: ConversationReaction? = nil, local: ContactLocal? = nil
  ) -> Conversation {
    var conversation = toDomainModel(entity, lastMessage: lastMessage, log: log)
    conversation.lastReaction = lastReaction
    conversation.nickname = local?.nickname
    conversation.localPictureRev = local?.pictureRev
    return conversation
  }

  /// `toDomainModel(_:lastMessage:)`, warning on `log` when a type or a status falls back.
  static func toDomainModel(_ entity: ConversationRecord, lastMessage: Message?, log: NyxLog)
    -> Conversation
  {
    Conversation(
      id: entity.id,
      name: entity.displayName,
      participants: deserializeParticipants(entity.participants),
      lastMessage: lastMessage,
      unreadCount: entity.unreadCount,
      isPinned: entity.isPinned,
      mutedUntil: entity.mutedUntil,
      createdAt: entity.timestamp,
      updatedAt: entity.timestamp,
      type: parseType(entity.type, log: log),
      status: parseStatus(entity.status, log: log),
      avatarUrl: entity.logoUrl,
      orgId: entity.orgId,
      disappearSecs: entity.disappearSecs,
      disappearRev: entity.disappearRev,
      nameRev: entity.nameRev,
      avatarRev: entity.avatarRev,
      hasAvatar: entity.hasAvatar,
      shareAvatar: entity.shareAvatar,
      verifiedVia: entity.verifiedVia,
      verifiedAt: entity.verifiedAt,
      scanIntake: entity.scanIntake,
      scanNonce: entity.scanNonce,
      pairSecret: entity.pairSecret,
      isHidden: entity.isHidden,
      markedUnread: entity.markedUnread,
      blocked: entity.blocked,
      isArchived: entity.isArchived,
      draftText: entity.draftText,
      draftReplyToId: entity.draftReplyToId,
      draftAt: entity.draftAt,
      unreadMention: entity.unreadMention)
  }

  /// The conversation type `raw` names, or `direct` for a name this build does not know.
  ///
  /// The mapper is on the path of every conversation list, so a row written by a newer build, or
  /// a corrupted one, degrades one entry instead of emptying the list. `direct` renders, and routes
  /// messages through the pairwise path the participants already describe.
  private static func parseType(_ raw: String, log: NyxLog) -> ConversationType {
    if let type = KotlinEnumName.value(raw, of: ConversationType.self) { return type }
    log.warning("Unknown conversation type in the database, defaulting to DIRECT")
    return .direct
  }

  /// The conversation status `raw` names, or `active` for a name this build does not know: an
  /// unreadable status must not hide a conversation from the list or turn sending off in it.
  private static func parseStatus(_ raw: String, log: NyxLog) -> ConversationStatus {
    if let status = KotlinEnumName.value(raw, of: ConversationStatus.self) { return status }
    log.warning("Unknown conversation status in the database, defaulting to ACTIVE")
    return .active
  }

  /// The row of `conversation`: its `updatedAt` is the timestamp, its avatar the logo URL.
  public static func toEntity(_ conversation: Conversation) -> ConversationRecord {
    ConversationRecord(
      id: conversation.id,
      displayName: conversation.name,
      participants: serializeParticipants(conversation.participants),
      unreadCount: conversation.unreadCount,
      isPinned: conversation.isPinned,
      mutedUntil: conversation.mutedUntil,
      timestamp: conversation.updatedAt,
      type: conversation.type.rawValue,
      status: conversation.status.rawValue,
      orgId: conversation.orgId,
      logoUrl: conversation.avatarUrl,
      disappearSecs: conversation.disappearSecs,
      disappearRev: conversation.disappearRev,
      nameRev: conversation.nameRev,
      avatarRev: conversation.avatarRev,
      hasAvatar: conversation.hasAvatar,
      shareAvatar: conversation.shareAvatar,
      verifiedVia: conversation.verifiedVia,
      verifiedAt: conversation.verifiedAt,
      scanIntake: conversation.scanIntake,
      scanNonce: conversation.scanNonce,
      pairSecret: conversation.pairSecret,
      isHidden: conversation.isHidden,
      markedUnread: conversation.markedUnread,
      blocked: conversation.blocked,
      isArchived: conversation.isArchived,
      draftText: conversation.draftText,
      draftReplyToId: conversation.draftReplyToId,
      draftAt: conversation.draftAt,
      unreadMention: conversation.unreadMention)
  }

  /// Whether `entity` has `participantDid` as a participant: its participants read, and their
  /// `userId` compared exactly, code unit for code unit. The SQL that finds candidates can only
  /// match the serialized text, which holds peer-supplied display names too, so a substring hit is
  /// not a participant.
  public static func hasParticipant(_ entity: ConversationRecord, _ participantDid: String)
    -> Bool
  {
    deserializeParticipants(entity.participants).contains {
      $0.userId.utf8.elementsEqual(participantDid.utf8)
    }
  }

  /// Whether `entity` holds `did`: as a participant, or as the DID its contact moved away from and
  /// may come back on (`Participant.formerDid`). For the checks that a DID a peer chose is nobody's
  /// yet; routing asks `hasParticipant(_:_:)`.
  public static func claimsDid(_ entity: ConversationRecord, _ did: String) -> Bool {
    claimedIds(entity.participants).contains { $0.utf8.elementsEqual(did.utf8) }
  }

  /// The DIDs a serialized participants column holds, as `claimsDid(_:_:)` counts them.
  public static func claimedIds(_ participantsJson: String) -> [String] {
    deserializeParticipants(participantsJson).flatMap {
      [$0.userId, $0.formerDid].compactMap { $0 }
    }
  }

  /// The participant DIDs (`userId`) of a serialized participants column, read as
  /// `hasParticipant(_:_:)` reads them.
  public static func participantIds(_ participantsJson: String) -> [String] {
    deserializeParticipants(participantsJson).map(\.userId)
  }

  /// The DIDs a serialized participants column marks as ours (`isCurrentUser`), read as
  /// `participantIds(_:)` reads them; none for a column that does not read.
  public static func currentUserIds(_ participantsJson: String) -> [String] {
    deserializeParticipants(participantsJson).filter(\.isCurrentUser).map(\.userId)
  }

  /// The DIDs a serialized participants column names beside ours, read as `participantIds(_:)`
  /// reads them.
  static func peerIds(_ participantsJson: String) -> [String] {
    deserializeParticipants(participantsJson).filter { !$0.isCurrentUser }.map(\.userId)
  }

  /// The first of `entities` that has `participantDid` as a participant (`hasParticipant(_:_:)`).
  public static func firstWithParticipant(
    _ entities: [ConversationRecord], _ participantDid: String
  ) -> ConversationRecord? {
    entities.first { hasParticipant($0, participantDid) }
  }

  /// `toDomainModel(_:lastMessage:)` of each of `entities`, in order, with the last message
  /// `lastMessages` holds under its id. An id matches a key code unit for code unit, as Kotlin's
  /// `Map<String, Message>` compares its keys with `String.equals`, never by Swift's canonical
  /// equivalence: a row whose id is "\u{212A}" (KELVIN SIGN) takes no message held under "K".
  public static func toDomainModels(
    _ entities: [ConversationRecord], lastMessages: [String: Message] = [:]
  ) -> [Conversation] {
    // The keys of a Swift dictionary are canonically distinct, so their code units are too
    let byCodeUnits = Dictionary(
      uniqueKeysWithValues: lastMessages.map { (Array($0.key.utf8), $0.value) })
    return entities.map { toDomainModel($0, lastMessage: byCodeUnits[Array($0.id.utf8)]) }
  }

  /// `toEntity(_:)` of each of `conversations`, in order.
  public static func toEntities(_ conversations: [Conversation]) -> [ConversationRecord] {
    conversations.map(toEntity)
  }

  /// The participants column of `participants`, the text Gson writes on Android.
  ///
  /// Public because the whistle accept rewrites this column alone: the organisation participant's
  /// DID is rebound from the public opener DID to the per-thread DID, and nothing else of the row
  /// changes (`docs/protocols/whistles.md`, "Handshake messages").
  public static func serializeParticipants(_ participants: [Participant]) -> String {
    var text = "["
    for (index, participant) in participants.enumerated() {
      if index > 0 { text += "," }
      text += "{\"userId\":" + GsonText.quoted(participant.userId)
      text += ",\"displayName\":" + GsonText.quoted(participant.displayName)
      if let avatarUrl = participant.avatarUrl {
        text += ",\"avatarUrl\":" + GsonText.quoted(avatarUrl)
      }
      text += ",\"role\":" + GsonText.quoted(participant.role.rawValue)
      text += ",\"joinedAt\":\(participant.joinedAt)"
      text += ",\"isCurrentUser\":\(participant.isCurrentUser)"
      if let formerDid = participant.formerDid {
        text += ",\"formerDid\":" + GsonText.quoted(formerDid)
      }
      if let formerUntil = participant.formerUntil {
        text += ",\"formerUntil\":\(formerUntil)"
      }
      text += "}"
    }
    return text + "]"
  }

  /// The participants of a participants column, as the type documents; none when it does not
  /// read.
  public static func deserializeParticipants(_ json: String) -> [Participant] {
    guard let array = try? JSONArray(parsing: json) else { return [] }
    var participants: [Participant] = []
    for element in array {
      // Gson fills a field per member; a missing non-null Kotlin field fails the whole list
      guard case .object(let object)? = element, let participant = participant(object) else {
        return []
      }
      participants.append(participant)
    }
    return participants
  }

  /// The participant `object` describes, or nil where Gson's read into `ParticipantData`, or the
  /// `Participant` built from it, throws.
  private static func participant(_ object: JSONObject) -> Participant? {
    let names = FieldNames(of: object)
    guard let userId = requiredString(object.opt(names.userId)),
      let displayName = requiredString(object.opt(names.displayName)),
      let roleName = requiredString(object.opt(names.role)),
      let role = KotlinEnumName.value(roleName, of: ParticipantRole.self),
      case .some(let avatarUrl) = optionalString(names.avatarUrl.flatMap { object.opt($0) }),
      let joinedAt = long(object.opt(names.joinedAt)),
      let isCurrentUser = boolean(object.opt(names.isCurrentUser))
    else { return nil }
    return Participant(
      userId: userId, displayName: displayName, avatarUrl: avatarUrl, role: role,
      joinedAt: joinedAt, isCurrentUser: isCurrentUser,
      formerDid: optionalString(object.opt("formerDid")) ?? nil,
      formerUntil: object.has("formerUntil") ? long(object.opt("formerUntil")) : nil)
  }

  /// The names the members of one participant carry. Android's release builds up to 1.0.2 wrote the
  /// letters R8 gave the fields, in their order: `a` to `e` where it had dropped the avatar, `a` to
  /// `f` where it had not. Such rows come in a backup, or when an Android phone links this one.
  private struct FieldNames {
    var userId = "userId"
    var displayName = "displayName"
    var avatarUrl: String? = "avatarUrl"
    var role = "role"
    var joinedAt = "joinedAt"
    var isCurrentUser = "isCurrentUser"

    init(of object: JSONObject) {
      guard object.opt("a") != nil else { return }
      (userId, displayName) = ("a", "b")
      (avatarUrl, role, joinedAt, isCurrentUser) =
        object.opt("f") != nil ? ("c", "d", "e", "f") : (nil, "c", "d", "e")
    }
  }

  /// A string field that Kotlin declares non-null: the string, or nil when it is missing, `null`
  /// or of another type.
  private static func requiredString(_ value: JSONValue?) -> String? {
    value?.stringValue
  }

  /// A nullable string field: `.some(nil)` when it is missing or `null`, `.some(text)` for a
  /// string, and nil, a failed read, for another type.
  private static func optionalString(_ value: JSONValue?) -> String?? {
    switch value {
    case nil, .null?: .some(nil)
    case .string(let text)?: .some(text)
    default: nil
    }
  }

  /// A `Long` field: 0 when it is missing or `null`, the number when it is an integer or a
  /// fraction-free number in range (Gson's `nextLong`), and nil, a failed read, otherwise.
  private static func long(_ value: JSONValue?) -> Int64? {
    switch value {
    case nil, .null?: 0
    case .integer(let number)?: number
    case .double(let number)?: Int64(exactly: number)
    default: nil
    }
  }

  /// A `Boolean` field: false when it is missing or `null`, the boolean, and nil, a failed read,
  /// for another type.
  private static func boolean(_ value: JSONValue?) -> Bool? {
    switch value {
    case nil, .null?: false
    case .bool(let flag)?: flag
    default: nil
    }
  }
}

/// The string escapes of Gson's default `JsonWriter` (`htmlSafe`), which wrote every participants
/// column on Android.
private enum GsonText {
  /// `text` quoted: `"` and `\` escaped with a backslash, tab, backspace, newline, carriage return
  /// and form feed as `\t`, `\b`, `\n`, `\r` and `\f`, the other control characters below U+0020
  /// as `\u00xx` in lower-case hex, `<`, `>`, `&`, `=` and `'` as `\u003c`, `\u003e`, `\u0026`,
  /// `\u003d` and `\u0027`, and U+2028 and U+2029 as `\u2028` and `\u2029`; every other character
  /// as it is.
  static func quoted(_ text: String) -> String {
    var quoted = "\""
    for scalar in text.unicodeScalars {
      switch scalar {
      case "\"": quoted += "\\\""
      case "\\": quoted += "\\\\"
      case "\t": quoted += "\\t"
      case "\u{8}": quoted += "\\b"
      case "\n": quoted += "\\n"
      case "\r": quoted += "\\r"
      case "\u{C}": quoted += "\\f"
      case "<", ">", "&", "=", "'", "\u{2028}", "\u{2029}":
        quoted += unicodeEscape(scalar.value)
      case _ where scalar.value < 0x20:
        quoted += unicodeEscape(scalar.value)
      default:
        quoted.unicodeScalars.append(scalar)
      }
    }
    return quoted + "\""
  }

  /// `\u` and `value`, which is below U+10000, in four lower-case hex digits: Java's
  /// `String.format("\\u%04x", value)`.
  private static func unicodeEscape(_ value: UInt32) -> String {
    let digits = String(value, radix: 16)
    return "\\u" + String(repeating: "0", count: 4 - digits.count) + digits
  }
}
