/// A line the chat draws between messages about the chat itself, stored as a `SYSTEM` message whose
/// `content` is a code and never text, so each device draws it in its own language: nyx-android's
/// `SystemLine`.
public enum SystemLine: Sendable, Hashable, CustomStringConvertible {
  /// The chat's disappearing-messages setting changed to `secs` (0 for off). `byDid` is the DID the
  /// change came from in this chat, or nil when it was learned from a message's `timer` and no one
  /// set it in front of us.
  case timerChanged(secs: Int, byDid: String?)

  /// A member of the group joined, left, or was removed. `memberDid` is the member's group DID;
  /// `byDid` is the creator's group DID for a removal and nil for the other events.
  case memberChanged(event: MemberEvent, memberDid: String, byDid: String?)

  /// `byDid` pinned the message stored here under the local id `messageId`.
  case pinned(messageId: String, byDid: String)

  /// `byDid` took the pin off the message stored here under the local id `messageId`.
  case unpinned(messageId: String, byDid: String)

  /// `did` changed the name they go by in this chat from `was` to `now`.
  case nameChanged(did: String, was: String, now: String)

  /// `byDid`, the group's creator, renamed the group to `now`.
  case groupRenamed(byDid: String, now: String)

  /// `byDid`, the group's creator, set or removed the group's picture.
  case groupPictureChanged(byDid: String)

  /// `did`, a member of the chat, restored their device from a backup: the identity key we had
  /// pinned for them changed. iOS writes it; a build that does not know the code leaves it out.
  case deviceRestored(did: String)

  /// The DID the change came from in this chat, or nil when it is unknown or the event has none.
  public var byDid: String? {
    switch self {
    case .timerChanged(_, let byDid), .memberChanged(_, _, let byDid): byDid
    case .pinned(_, let byDid), .unpinned(_, let byDid): byDid
    case .nameChanged(let did, _, _): did
    case .groupRenamed(let byDid, _): byDid
    case .groupPictureChanged(let byDid): byDid
    case .deviceRestored(let did): did
    }
  }

  /// A DID is who is in this chat, so the description names only whether it is known.
  public var description: String {
    switch self {
    case .timerChanged(let secs, let byDid): "TimerChanged(secs=\(secs), byKnown=\(byDid != nil))"
    case .memberChanged(let event, _, let byDid):
      "MemberChanged(event=\(event.rawValue), byKnown=\(byDid != nil))"
    case .pinned: "Pinned"
    case .unpinned: "Unpinned"
    // Both name people
    case .nameChanged: "NameChanged"
    case .groupRenamed: "GroupRenamed"
    case .groupPictureChanged: "GroupPictureChanged"
    case .deviceRestored: "DeviceRestored"
    }
  }
}

/// What happened to the member a `SystemLine.memberChanged` is about.
public enum MemberEvent: String, Sendable, Hashable {
  case joined, left, removed, admin
}

/// Writes and reads the `content` of a `SYSTEM` message: `{"k":"timer","secs":int,"by":"did"?}` or
/// `{"k":"member","ev":"joined"|"left"|"removed"|"admin","did":"did","by":"did"?}`,
/// `{"k":"name","did":"did","was":"name","now":"name"}`, `{"k":"gname","by":"did","now":"name"}`,
/// `{"k":"gpic","by":"did"}` or `{"k":"restored","did":"did"}`.
public enum SystemLineCodec {
  private static let fieldKind = "k"
  private static let fieldSecs = "secs"
  private static let fieldBy = "by"
  private static let fieldEvent = "ev"
  private static let fieldDid = "did"
  private static let kindTimer = "timer"
  private static let kindMember = "member"
  private static let kindPin = "pin"
  private static let kindUnpin = "unpin"
  private static let fieldMessageId = "id"
  private static let kindName = "name"
  private static let kindGroupName = "gname"
  private static let kindGroupPicture = "gpic"
  private static let kindRestored = "restored"
  private static let fieldWas = "was"
  private static let fieldNow = "now"

  /// The content of the line for a timer change.
  public static func timerContent(secs: Int, byDid: String?) -> String {
    var json = JSONObject()
    json.put(fieldKind, kindTimer)
    json.put(fieldSecs, Int64(secs))
    if let byDid { json.put(fieldBy, byDid) }
    return json.serialized() ?? ""
  }

  /// The content of the line for a member who joined, left or was removed. `byDid` is written for
  /// a removal only.
  public static func memberContent(event: MemberEvent, memberDid: String, byDid: String?)
    -> String
  {
    var json = JSONObject()
    json.put(fieldKind, kindMember)
    json.put(fieldEvent, event.rawValue)
    json.put(fieldDid, memberDid)
    if event == .removed, let byDid { json.put(fieldBy, byDid) }
    return json.serialized() ?? ""
  }

  /// The content of the line for a message `byDid` pinned, stored under the local id `messageId`.
  public static func pinContent(messageId: String, byDid: String) -> String {
    var json = JSONObject()
    json.put(fieldKind, kindPin)
    json.put(fieldMessageId, messageId)
    json.put(fieldBy, byDid)
    return json.serialized() ?? ""
  }

  /// The content of the line for a message `byDid` unpinned, stored under the local id `messageId`.
  public static func unpinContent(messageId: String, byDid: String) -> String {
    var json = JSONObject()
    json.put(fieldKind, kindUnpin)
    json.put(fieldMessageId, messageId)
    json.put(fieldBy, byDid)
    return json.serialized() ?? ""
  }

  /// The content of the line for a name `did` changed from `was` to `now`.
  public static func nameContent(did: String, was: String, now: String) -> String {
    var json = JSONObject()
    json.put(fieldKind, kindName)
    json.put(fieldDid, did)
    json.put(fieldWas, was)
    json.put(fieldNow, now)
    return json.serialized() ?? ""
  }

  /// The content of the line for the group's rename to `now` by `byDid`.
  public static func groupNameContent(byDid: String, now: String) -> String {
    var json = JSONObject()
    json.put(fieldKind, kindGroupName)
    json.put(fieldBy, byDid)
    json.put(fieldNow, now)
    return json.serialized() ?? ""
  }

  /// The content of the line for the group's picture set or removed by `byDid`.
  public static func groupPictureContent(byDid: String) -> String {
    var json = JSONObject()
    json.put(fieldKind, kindGroupPicture)
    json.put(fieldBy, byDid)
    return json.serialized() ?? ""
  }

  /// The content of the line for a member `did` whose device was restored.
  public static func restoredContent(did: String) -> String {
    var json = JSONObject()
    json.put(fieldKind, kindRestored)
    json.put(fieldDid, did)
    return json.serialized() ?? ""
  }

  /// The line `content` holds, or nil when it is not a code this build knows.
  public static func decode(_ content: String) -> SystemLine? {
    guard content.hasPrefix("{"), let json = try? JSONObject(parsing: content) else { return nil }
    switch json.opt(fieldKind)?.stringValue {
    case kindTimer: return decodeTimer(json)
    case kindMember: return decodeMember(json)
    case kindPin: return decodePin(json)
    case kindUnpin: return decodePin(json, pinned: false)
    case kindName: return decodeName(json)
    case kindGroupName: return decodeGroupName(json)
    case kindGroupPicture:
      guard let by = json.opt(fieldBy)?.stringValue, !AndroidText.isBlank(by) else { return nil }
      return .groupPictureChanged(byDid: by)
    case kindRestored:
      guard let did = json.opt(fieldDid)?.stringValue, !AndroidText.isBlank(did) else { return nil }
      return .deviceRestored(did: did)
    default: return nil
    }
  }

  private static func decodeMember(_ json: JSONObject) -> SystemLine? {
    guard let event = json.opt(fieldEvent)?.stringValue.flatMap(MemberEvent.init(rawValue:)),
      let did = json.opt(fieldDid)?.stringValue, !AndroidText.isBlank(did)
    else { return nil }
    let by = json.opt(fieldBy)?.stringValue
    if event == .removed {
      guard let by, !AndroidText.isBlank(by) else { return nil }
      return .memberChanged(event: event, memberDid: did, byDid: by)
    }
    return .memberChanged(event: event, memberDid: did, byDid: nil)
  }

  private static func decodePin(_ json: JSONObject, pinned: Bool = true) -> SystemLine? {
    guard let id = json.opt(fieldMessageId)?.stringValue, !AndroidText.isBlank(id),
      let by = json.opt(fieldBy)?.stringValue, !AndroidText.isBlank(by)
    else { return nil }
    return pinned ? .pinned(messageId: id, byDid: by) : .unpinned(messageId: id, byDid: by)
  }

  private static func decodeName(_ json: JSONObject) -> SystemLine? {
    guard let did = json.opt(fieldDid)?.stringValue, !AndroidText.isBlank(did),
      let was = json.opt(fieldWas)?.stringValue,
      let now = json.opt(fieldNow)?.stringValue, !AndroidText.isBlank(now)
    else { return nil }
    return .nameChanged(did: did, was: was, now: now)
  }

  private static func decodeGroupName(_ json: JSONObject) -> SystemLine? {
    guard let by = json.opt(fieldBy)?.stringValue, !AndroidText.isBlank(by),
      let now = json.opt(fieldNow)?.stringValue, !AndroidText.isBlank(now)
    else { return nil }
    return .groupRenamed(byDid: by, now: now)
  }

  private static func decodeTimer(_ json: JSONObject) -> SystemLine? {
    guard
      let secs = json.opt(fieldSecs)?.integerValue, secs >= 0, secs <= Int64(Int32.max)
    else { return nil }
    return .timerChanged(secs: Int(secs), byDid: json.opt(fieldBy)?.stringValue)
  }
}
