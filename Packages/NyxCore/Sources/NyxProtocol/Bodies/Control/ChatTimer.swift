/// A chat's disappearing-messages setting as it travels: `{"secs": int, "rev": int}`
/// (`docs/protocols/whistles.md`, "Messages, receipts and the ratchet").
///
/// `secs` is 0 for off, otherwise `ChatTimerCodec.minSecs` to `ChatTimerCodec.maxSecs`. `rev` is the
/// setting's revision, 1 to `ChatTimerCodec.maxRev`: the setter sends the revision it knows plus
/// one. On a content message the same object is both that message's own lifetime and the sender's
/// view of the chat's setting, so there is one value and nothing to disagree.
public struct ChatTimer: Sendable, Hashable {
  public var secs: Int
  public var rev: Int64

  public init(secs: Int, rev: Int64) {
    self.secs = secs
    self.rev = rev
  }
}

/// Reads and orders `ChatTimer`s: the `timer` member of a chat body and of an attachment descriptor
/// body, and the body of a `chat-timer` frame.
///
/// The two readings differ on purpose. A content message is never dropped for its timer, so
/// `ofMessage` clamps `secs` into range and reads an unusable value as absent. A `chat-timer` frame
/// has nothing else in it, so `ofFrame` refuses an out-of-range value and the frame is dropped.
public enum ChatTimerCodec {
  public static let fieldTimer = "timer"
  private static let fieldSecs = "secs"
  private static let fieldRev = "rev"

  /// The shortest lifetime a timer sets, in seconds.
  public static let minSecs = 30

  /// The longest, 28 days.
  public static let maxSecs = 2_419_200

  /// The highest revision, 2^53 - 1: the largest integer every JSON implementation reads exactly.
  /// Stepping a chat there takes about 2^43 frames of `maxRevJump` each, so the ceiling is never
  /// reached by honest use or by a member's frames.
  public static let maxRev: Int64 = 9_007_199_254_740_991

  /// The highest revision a group invite may seed its group with, 2^31: far past any honest
  /// history and far below `maxRev`, so an invite cannot start a group at the ceiling.
  public static let maxInviteRev: Int64 = 2_147_483_648

  /// How far past the local revision a received one may be before it is ignored, so one member
  /// cannot pin the setting forever by sending a huge revision.
  public static let maxRevJump: Int64 = 1_024

  /// The lifetimes the chat settings offer, in seconds: off, 1 minute, 5 minutes, 1 hour, 1 day and 1 week.
  /// Every one is a value `ofFrame` takes, and a receiver adopts any lifetime in range, so the list
  /// is what this build offers and not what a peer may send.
  public static let choices = [0, 60, 300, 3_600, 86_400, 604_800]

  /// `timer` as its wire object: `{"secs", "rev"}`, in that order.
  public static func toJSON(_ timer: ChatTimer) -> JSONObject {
    var json = JSONObject()
    json.put(fieldSecs, Int64(timer.secs))
    json.put(fieldRev, timer.rev)
    return json
  }

  /// The DIDComm document of a `chat-timer` frame from `from` to `to`, under a fresh id: the frame
  /// is a message of its own, never the id of anything it is about, or the inbound journal would
  /// take it for a duplicate. The body is `timer` as `toJSON(_:)` writes it.
  public static func frameOf(
    _ timer: ChatTimer, from: String, to: String, id: String = WireLimits.newID()
  ) -> String {
    ControlEnvelope.frame(.chatTimer, body: toJSON(timer), from: from, to: to, id: id)
  }

  /// The timer a content message carries in `value`, its `timer` member, or nil when it carries
  /// none that can be read. `secs` is clamped into 0 or `minSecs`...`maxSecs`: a value below zero
  /// reads as off, one from 1 to 29 as `minSecs`, one above `maxSecs` as `maxSecs`. A `secs` or
  /// `rev` that is not a JSON integer, and a `rev` below 1 or past `maxRev`, make the whole timer
  /// absent. The message is stored either way.
  public static func ofMessage(_ value: JSONValue?) -> ChatTimer? {
    guard let object = value?.objectValue,
      let secs = object.opt(fieldSecs)?.integerValue,
      let rev = revOf(object.opt(fieldRev))
    else { return nil }
    let clamped =
      if secs <= 0 {
        0
      } else if secs < Int64(minSecs) {
        minSecs
      } else if secs > Int64(maxSecs) {
        maxSecs
      } else {
        Int(secs)
      }
    return ChatTimer(secs: clamped, rev: rev)
  }

  /// The timer a group invite carries in `value`, its `timer` member: `ofMessage`'s reading, and
  /// absent when its `rev` is past `maxInviteRev`.
  public static func ofInvite(_ value: JSONValue?) -> ChatTimer? {
    guard let timer = ofMessage(value), timer.rev <= maxInviteRev else { return nil }
    return timer
  }

  /// The timer a `chat-timer` frame's `body` carries, or nil when the frame is to be dropped:
  /// `secs` must be a JSON integer, 0 or within `minSecs`...`maxSecs`, and `rev` an integer from 1
  /// to `maxRev`.
  public static func ofFrame(_ body: JSONValue?) -> ChatTimer? {
    guard let body = body?.objectValue, let secs = body.opt(fieldSecs)?.integerValue,
      secs == 0 || (Int64(minSecs)...Int64(maxSecs)).contains(secs),
      let rev = revOf(body.opt(fieldRev))
    else { return nil }
    return ChatTimer(secs: Int(secs), rev: rev)
  }

  /// Whether `incoming` replaces `current`: the higher revision wins; on a tie the shorter non-zero
  /// `secs` wins and off loses. An equal pair replaces nothing, which is what makes a replayed
  /// frame a no-op.
  public static func supersedes(_ incoming: ChatTimer, _ current: ChatTimer) -> Bool {
    if incoming.rev != current.rev { return incoming.rev > current.rev }
    if incoming.secs == current.secs { return false }
    if current.secs == 0 { return true }
    if incoming.secs == 0 { return false }
    return incoming.secs < current.secs
  }

  /// Whether `incoming` is within `maxRevJump` of `current`'s revision, or below it. A sum past the
  /// `Int64` range is a limit nothing exceeds, where Kotlin's `Long` would wrap.
  public static func isWithinJump(_ incoming: ChatTimer, _ current: ChatTimer) -> Bool {
    let (limit, overflow) = current.rev.addingReportingOverflow(maxRevJump)
    return overflow || incoming.rev <= limit
  }

  private static func revOf(_ value: JSONValue?) -> Int64? {
    guard let rev = value?.integerValue, (1...maxRev).contains(rev) else { return nil }
    return rev
  }
}
