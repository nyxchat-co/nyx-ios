import NyxFoundation

/// A name and the revision its writer gave it: `{"rev": int, "value": string}`. The description
/// names no value.
public struct ProfileName: Sendable, Hashable, CustomStringConvertible {
  public var rev: Int64
  public var value: String

  public init(rev: Int64, value: String) {
    self.rev = rev
    self.value = value
  }

  public var description: String { "ProfileName" }
}

/// A picture and the revision its writer gave it: `{"rev": int, "jpeg": base64}`, or `{"rev": int}`
/// for "no picture" (`jpeg` nil). The description names no byte.
public struct ProfileAvatar: Sendable, Hashable, CustomStringConvertible {
  public var rev: Int64
  public var jpeg: [UInt8]?

  public init(rev: Int64, jpeg: [UInt8]?) {
    self.rev = rev
    self.jpeg = jpeg
  }

  public var description: String { "ProfileAvatar" }
}

/// A `profile` or `group-info` frame, read: the sender's `name` and `avatar` registers, each nil
/// when the frame carries none that reads (at least one is set), and for `group-info` the group it
/// is about (`groupId`, nil for a `profile`). The description names none of them.
public struct ProfileFrame: Sendable, Hashable, CustomStringConvertible {
  public var groupId: String?
  public var name: ProfileName?
  public var avatar: ProfileAvatar?

  public init(groupId: String?, name: ProfileName? = nil, avatar: ProfileAvatar? = nil) {
    self.groupId = groupId
    self.name = name
    self.avatar = avatar
  }

  public var description: String { "ProfileFrame" }
}

/// The `profile` frame, `https://didcomm.org/navia/1.0/profile`, with the body
/// `{"name": {"rev": int, "value": string}, "avatar": {"rev": int, "jpeg": base64}}` (each member
/// optional), and the `group-info` frame, `.../group-info`, with `{"group_id": string, "name": {...},
/// "avatar": {...}}`: nyx-android's `ProfileCodec` (`profile_frames_fixture.json`).
///
/// Each register has one writer: a peer writes its own name and picture, the creator the group's.
/// So a register applies when its revision is above the stored one, and nothing else decides
/// between two. A member that does not read is dropped alone: the other still applies.
public enum ProfileCodec {
  /// The highest revision, 2^53 - 1.
  public static let maxRev = ChatTimerCodec.maxRev

  /// Largest picture, in bytes of JPEG: a link preview's thumbnail, the same object.
  public static let maxAvatarBytes = LinkPreviewCodec.maxThumbBytes

  /// Base64 of `maxAvatarBytes` bytes, padded.
  public static let maxAvatarBase64Length = (maxAvatarBytes + 2) / 3 * 4

  private static let fieldName = "name"
  private static let fieldAvatar = "avatar"
  private static let fieldJpeg = "jpeg"
  private static let fieldRev = "rev"
  private static let fieldValue = "value"
  private static let fieldGroupId = "group_id"

  /// The `profile` frame `body` holds, or nil when it carries no name that reads.
  public static func parseProfile(_ body: JSONValue?) -> ProfileFrame? {
    framed(groupId: nil, body)
  }

  /// The `group-info` frame `body` holds, or nil when it names no group or carries no name that
  /// reads.
  public static func parseGroupInfo(_ body: JSONValue?) -> ProfileFrame? {
    guard let groupId = body?.objectValue?.opt(fieldGroupId)?.stringValue,
      !AndroidText.isBlank(groupId)
    else { return nil }
    return framed(groupId: groupId, body)
  }

  /// Whether a register arriving at `incoming` replaces one stored at `stored`: only a higher
  /// revision does.
  public static func supersedes(_ incoming: Int64, _ stored: Int64) -> Bool { incoming > stored }

  /// The revision for a change made at `nowMs` to a register stored at `stored`, or nil when
  /// `stored` is at the ceiling.
  public static func nextRev(stored: Int64, nowMs: Int64) -> Int64? {
    let (next, overflow) = stored.addingReportingOverflow(1)
    if overflow { return nil }
    let rev = max(nowMs, next)
    return (1...maxRev).contains(rev) ? rev : nil
  }

  /// The DIDComm document of a `profile` frame from `from` to `to`, under a fresh id.
  public static func profileFrameOf(
    _ name: ProfileName? = nil, avatar: ProfileAvatar? = nil, from: String, to: String,
    id: String = WireLimits.newID()
  ) -> String {
    var body = JSONObject()
    if let name { body.put(fieldName, encoded(name)) }
    if let avatar { body.put(fieldAvatar, encoded(avatar)) }
    return ControlEnvelope.frame(.profile, body: body, from: from, to: to, id: id)
  }

  /// The DIDComm document of a `group-info` frame about `groupId` from `from` to `to`, under a
  /// fresh id.
  public static func groupInfoFrameOf(
    groupId: String, _ name: ProfileName? = nil, avatar: ProfileAvatar? = nil, from: String,
    to: String, id: String = WireLimits.newID()
  ) -> String {
    var body = JSONObject()
    body.put(fieldGroupId, groupId)
    if let name { body.put(fieldName, encoded(name)) }
    if let avatar { body.put(fieldAvatar, encoded(avatar)) }
    return ControlEnvelope.frame(.groupInfo, body: body, from: from, to: to, id: id)
  }

  private static func encoded(_ name: ProfileName) -> JSONObject {
    var json = JSONObject()
    json.put(fieldRev, name.rev)
    json.put(fieldValue, name.value)
    return json
  }

  /// Whether `bytes` are a picture that may travel: a JPEG of at most `maxAvatarBytes`.
  public static func isAvatar(_ bytes: [UInt8]) -> Bool {
    bytes.count <= maxAvatarBytes && LinkPreviewCodec.looksLikeJpeg(bytes)
  }

  private static func encoded(_ avatar: ProfileAvatar) -> JSONObject {
    var json = JSONObject()
    json.put(fieldRev, avatar.rev)
    if let jpeg = avatar.jpeg {
      precondition(
        isAvatar(jpeg),
        "a picture is a JPEG of at most \(maxAvatarBytes) bytes")
      json.put(fieldJpeg, JavaBase64.encode(jpeg))
    }
    return json
  }

  private static func framed(groupId: String?, _ body: JSONValue?) -> ProfileFrame? {
    let name = nameOf(body)
    let avatar = avatarOf(body)
    if name == nil && avatar == nil { return nil }
    return ProfileFrame(groupId: groupId, name: name, avatar: avatar)
  }

  /// The picture register, or nil when it does not read: a bad revision, a `jpeg` that is not a
  /// string or null, or one that is not base64, is over the limit or does not open like a JPEG. A
  /// missing or null `jpeg` is the removal.
  private static func avatarOf(_ body: JSONValue?) -> ProfileAvatar? {
    guard let register = body?.objectValue?.opt(fieldAvatar)?.objectValue,
      let rev = register.opt(fieldRev)?.integerValue, (1...maxRev).contains(rev)
    else { return nil }
    switch register.opt(fieldJpeg) {
    case nil, .null:
      return ProfileAvatar(rev: rev, jpeg: nil)
    case .string(let encoded):
      guard encoded.utf16.count <= maxAvatarBase64Length,
        let bytes = JavaBase64.decode(encoded), bytes.count <= maxAvatarBytes,
        LinkPreviewCodec.looksLikeJpeg(bytes)
      else { return nil }
      return ProfileAvatar(rev: rev, jpeg: bytes)
    default:
      return nil
    }
  }

  private static func nameOf(_ body: JSONValue?) -> ProfileName? {
    guard let register = body?.objectValue?.opt(fieldName)?.objectValue,
      let rev = register.opt(fieldRev)?.integerValue, (1...maxRev).contains(rev),
      let raw = register.opt(fieldValue)?.stringValue
    else { return nil }
    let value = DisplayNameSanitizer.sanitize(raw)
    if AndroidText.isBlank(value) { return nil }
    return ProfileName(rev: rev, value: value)
  }
}
