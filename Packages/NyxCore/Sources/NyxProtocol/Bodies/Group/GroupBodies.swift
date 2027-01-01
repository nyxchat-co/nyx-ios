// The bodies of the five group messages (`docs/protocols/groups.md`). nyx-android builds them in
// `GroupRepositoryImpl` and reads them in `IncomingGroupMessageHandler`, which parses and checks
// the required members only; everything else, the sender proof included, is the handler's and the
// repository's. Every member reads as `optString` reads it (`AndroidText.optString`), and a member
// is "blank" by Kotlin's `isBlank` (`AndroidText.isBlank`).

/// The body of a `group-invite`, inviter to invitee over their pairwise chat.
public struct GroupInviteBody: Sendable, Equatable {
  public var groupId: String
  /// The inviter's group DID: `did`.
  public var inviterGroupDid: String
  public var nonce: String
  /// Empty when the inviter sent none.
  public var groupName: String
  /// A fallback only: the receiver prefers the name its own pairwise chat knows the inviter by.
  public var inviterName: String
  /// The pairwise DID the invite was sent to (E5b); nil from an older inviter.
  public var invitee: String?
  /// The group's creator (E4.1b), when the inviter knows it: `admin_did`.
  public var adminDid: String?
  /// The inviter's `rk`: the keys the Olm session to `inviterGroupDid` starts from. Nil when the
  /// body has none or one that is not a whole bundle.
  public var bundle: PeerBundle?
  /// The group's disappearing-messages setting, once it has had one, so the invitee starts under
  /// it: `timer`. Written by `encoded()`; the receiver reads it with `ChatTimerCodec.ofInvite`.
  public var timer: ChatTimer?

  public init(
    groupId: String,
    inviterGroupDid: String,
    nonce: String,
    groupName: String,
    inviterName: String,
    invitee: String?,
    adminDid: String?,
    bundle: PeerBundle? = nil,
    timer: ChatTimer? = nil
  ) {
    self.groupId = groupId
    self.inviterGroupDid = inviterGroupDid
    self.nonce = nonce
    self.groupName = groupName
    self.inviterName = inviterName
    self.invitee = invitee
    self.adminDid = adminDid
    self.bundle = bundle
    self.timer = timer
  }

  /// `group_id`, `did`, `nonce`, `group_name`, `inviter_name`, then `invitee`, `rk`, `admin_did`
  /// and `timer` when set, in that order.
  public func encoded() -> JSONObject {
    var body = JSONObject([
      "group_id": .string(groupId),
      "did": .string(inviterGroupDid),
      "nonce": .string(nonce),
      "group_name": .string(groupName),
      "inviter_name": .string(inviterName),
    ])
    body["invitee"] = invitee.map(JSONValue.string)
    body["rk"] = bundle.map { JSONValue.object($0.encoded()) }
    body["admin_did"] = adminDid.map(JSONValue.string)
    body[ChatTimerCodec.fieldTimer] = timer.map { JSONValue.object(ChatTimerCodec.toJSON($0)) }
    return body
  }

  /// The invite `body` carries, or nil when it is not an object or its `group_id`, `did` or
  /// `nonce` is blank. A blank `invitee` or `admin_did` reads as none; a missing name as empty; a
  /// missing or malformed `rk` as no bundle, which the handler refuses.
  public static func decode(_ body: JSONValue?) -> GroupInviteBody? {
    guard let body = body?.objectValue else { return nil }
    let groupId = text(body, "group_id")
    let inviterGroupDid = text(body, "did")
    let nonce = text(body, "nonce")
    guard !AndroidText.isBlank(groupId), !AndroidText.isBlank(inviterGroupDid),
      !AndroidText.isBlank(nonce)
    else { return nil }
    return GroupInviteBody(
      groupId: groupId,
      inviterGroupDid: inviterGroupDid,
      nonce: nonce,
      groupName: text(body, "group_name"),
      inviterName: text(body, "inviter_name"),
      invitee: optionalText(body, "invitee"),
      adminDid: optionalText(body, "admin_did"),
      bundle: PeerBundle.decode(rk: body["rk"])
    )
  }
}

/// The body of a `group-invite-accept`, invitee's new group DID to the inviter's group DID.
public struct GroupInviteAcceptBody: Sendable, Equatable {
  public var groupId: String
  public var nonce: String
  /// The accepter's name; empty when it sent none, and the inviter then uses the name it invited
  /// them by.
  public var name: String
  /// The accepter's pairwise DID in the chat the invite came over (E5b); nil from an older client.
  public var invitee: String?

  public init(groupId: String, nonce: String, name: String, invitee: String?) {
    self.groupId = groupId
    self.nonce = nonce
    self.name = name
    self.invitee = invitee
  }

  /// `group_id`, `nonce`, `name`, then `invitee` when set, in that order.
  public func encoded() -> JSONObject {
    var body = JSONObject([
      "group_id": .string(groupId), "nonce": .string(nonce), "name": .string(name),
    ])
    body["invitee"] = invitee.map(JSONValue.string)
    return body
  }

  /// The accept `body` carries, or nil when it is not an object or its `group_id` or `nonce` is
  /// blank. A blank `invitee` reads as none. The handler requires `from` beside these.
  public static func decode(_ body: JSONValue?) -> GroupInviteAcceptBody? {
    guard let body = body?.objectValue else { return nil }
    let groupId = text(body, "group_id")
    let nonce = text(body, "nonce")
    guard !AndroidText.isBlank(groupId), !AndroidText.isBlank(nonce) else { return nil }
    return GroupInviteAcceptBody(
      groupId: groupId,
      nonce: nonce,
      name: text(body, "name"),
      invitee: optionalText(body, "invitee")
    )
  }
}

/// One member of a `group-members` roster.
public struct GroupRosterEntry: Sendable, Equatable {
  /// May be empty: a nameless member is still a member, shown by the tail of its DID.
  public var name: String
  public var groupDid: String
  /// Whether the entry is marked as the group's creator (E4.1b).
  public var isAdmin: Bool

  public init(name: String, groupDid: String, isAdmin: Bool = false) {
    self.name = name
    self.groupDid = groupDid
    self.isAdmin = isAdmin
  }
}

/// The body of a `group-members` roster, a member's group DID to every other member's.
public struct GroupMembersBody: Sendable, Equatable {
  public var groupId: String
  public var members: [GroupRosterEntry]

  public init(groupId: String, members: [GroupRosterEntry]) {
    self.groupId = groupId
    self.members = members
  }

  /// `group_id` and `members`, each `{"name", "did"}` and `"admin": true` on the creator only.
  public func encoded() -> JSONObject {
    let entries: [JSONValue] = members.map { member in
      var entry = JSONObject(["name": .string(member.name), "did": .string(member.groupDid)])
      if member.isAdmin { entry["admin"] = .bool(true) }
      return .object(entry)
    }
    return JSONObject(["group_id": .string(groupId), "members": .array(JSONArray(entries))])
  }

  /// The roster `body` carries, or nil when it is not an object, its `members` is not an array or
  /// its `group_id` is blank.
  ///
  /// `members` holds the routable entries in order: an entry that is not an object, or whose `did`
  /// is blank, is dropped; one whose name is blank is kept. Only a literal `true` marks the
  /// creator. It may be empty, and the handler then applies nothing. The cap on how many entries
  /// are applied, `AppConstants.Group.maxRosterEntries`, is the repository's.
  public static func decode(_ body: JSONValue?) -> GroupMembersBody? {
    guard let body = body?.objectValue, let entries = body["members"]?.arrayValue else {
      return nil
    }
    let groupId = text(body, "group_id")
    guard !AndroidText.isBlank(groupId) else { return nil }
    let members = entries.compactMap { entry -> GroupRosterEntry? in
      guard let entry = entry?.objectValue else { return nil }
      let did = text(entry, "did")
      guard !AndroidText.isBlank(did) else { return nil }
      return GroupRosterEntry(
        name: text(entry, "name"), groupDid: did, isAdmin: entry["admin"] == .bool(true))
    }
    return GroupMembersBody(groupId: groupId, members: members)
  }
}

/// The body of a `group-leave` (E4.1a), the leaving member's group DID to every member it knows.
public struct GroupLeaveBody: Sendable, Equatable {
  public var groupId: String
  /// Whether the leaver also asks the members to delete every message it sent to the group
  /// (`"erase": true`). The member is present only when it is set.
  public var erase: Bool
  /// The group DID of the member the leaving admin hands the group to (`"admin"`); nil in every
  /// other leave.
  public var admin: String?

  public init(groupId: String, erase: Bool = false, admin: String? = nil) {
    self.groupId = groupId
    self.erase = erase
    self.admin = admin
  }

  /// `{"group_id"}`, `"erase": true` after it when the leaver asked for it, and `"admin"` when the
  /// leaver names who takes over.
  public func encoded() -> JSONObject {
    var body = JSONObject(["group_id": .string(groupId)])
    if erase { body.put("erase", true) }
    if let admin { body.put("admin", admin) }
    return body
  }

  /// The leave `body` carries, or nil when it is not an object or its `group_id` is blank. `erase`
  /// is set only by the Boolean `true`: a string, a number or anything else is no request. `admin`
  /// is a string that is not blank and no longer than a DID may be.
  public static func decode(_ body: JSONValue?) -> GroupLeaveBody? {
    guard let body = body?.objectValue else { return nil }
    let groupId = text(body, "group_id")
    return AndroidText.isBlank(groupId)
      ? nil
      : GroupLeaveBody(
        groupId: groupId, erase: body["erase"] == .bool(true), admin: successor(body["admin"]))
  }

  private static func successor(_ value: JSONValue?) -> String? {
    guard case .string(let did)? = value, !AndroidText.isBlank(did),
      did.utf16.count <= PeerDID.maxCharacters
    else { return nil }
    return did
  }
}

/// The body of a `group-remove` (E4.1b), the creator's group DID to every member.
public struct GroupRemoveBody: Sendable, Equatable {
  public var groupId: String
  /// The removed member's group DID.
  public var did: String
  /// The creator passes on that the member left, to one who may have missed the leave.
  public var left: Bool

  public init(groupId: String, did: String, left: Bool = false) {
    self.groupId = groupId
    self.did = did
    self.left = left
  }

  /// `{"group_id", "did"}`, in that order, and `"left": true` for a leave passed on.
  public func encoded() -> JSONObject {
    var body = JSONObject(["group_id": .string(groupId), "did": .string(did)])
    if left { body.put("left", true) }
    return body
  }

  /// The removal `body` carries, or nil when it is not an object or its `group_id` or `did` is
  /// blank.
  public static func decode(_ body: JSONValue?) -> GroupRemoveBody? {
    guard let body = body?.objectValue else { return nil }
    let groupId = text(body, "group_id")
    let did = text(body, "did")
    guard !AndroidText.isBlank(groupId), !AndroidText.isBlank(did) else { return nil }
    return GroupRemoveBody(groupId: groupId, did: did, left: body.optBoolean("left"))
  }
}

/// `optString(name, "")`.
private func text(_ object: JSONObject, _ name: String) -> String {
  AndroidText.optString(object[name]) ?? ""
}

/// `optString(name, "").takeIf { it.isNotBlank() }`.
private func optionalText(_ object: JSONObject, _ name: String) -> String? {
  let value = text(object, name)
  return AndroidText.isBlank(value) ? nil : value
}
