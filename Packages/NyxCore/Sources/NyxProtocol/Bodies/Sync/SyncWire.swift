import Foundation
import NyxFoundation

/// Who may send an item (navia's `docs/protocol.md`, 7.7, "Who may send what").
public enum SyncSender: Sendable, Hashable {
  /// Any device of the account.
  case any
  /// Only the main device.
  case main
  /// Only a linked device, and only to the main device.
  case linked
}

/// The `t` of a sync item.
public enum SyncKind: String, Sendable, Hashable, CaseIterable {
  case sent
  case recv
  case read
  case conv
  case localDelete = "local-delete"
  case settings
  case picture
  case contact
  case deviceKeys = "device-keys"
  case lists
  case snapshot
  case ask
  case answer
  case tokens
  case ring
  case unlink
  case accountDelete = "account-delete"
  case left
  case closingsWant = "closings-want"
  case closings

  /// Which device may send an item of this kind. A receiver drops an item from any other.
  public var sender: SyncSender {
    switch self {
    case .sent, .read, .conv, .localDelete, .settings, .picture, .contact: .any
    case .recv, .lists, .snapshot, .answer, .tokens, .ring, .unlink, .accountDelete,
      .closingsWant:
      .main
    case .deviceKeys, .ask, .left, .closings: .linked
    }
  }
}

/// The state of one chat that `conv` carries: mute, pin, archive, block and nickname, as the device
/// that changed it holds them. The highest `rev` wins.
public struct SyncConversationState: Sendable, Hashable {
  public let conv: String
  public let rev: Int64
  /// Epoch ms the mute ends, `Int64.max` for always, `0` for not muted.
  public let muteUntil: Int64
  public let pinned: Bool
  public let archived: Bool
  public let blocked: Bool
  public let nickname: String?
  /// False when our picture was switched off for this contact. An item never switches it on.
  public let shareAvatar: Bool?
  /// Set when the chat was just marked unread by hand, or the mark taken off.
  public let unread: Bool?

  public init(
    conv: String, rev: Int64, muteUntil: Int64 = 0, pinned: Bool = false, archived: Bool = false,
    blocked: Bool = false, nickname: String? = nil, shareAvatar: Bool? = nil, unread: Bool? = nil
  ) {
    self.conv = conv
    self.rev = rev
    self.muteUntil = muteUntil
    self.pinned = pinned
    self.archived = archived
    self.blocked = blocked
    self.nickname = nickname
    self.shareAvatar = shareAvatar
    self.unread = unread
  }
}

/// The account settings `settings` carries. A member that is nil was not part of the change.
public struct SyncSettingsState: Sendable, Hashable {
  public let rev: Int64
  public let name: String?
  /// `standard`, `medium` or `maximum`.
  public let level: String?
  /// The profile revision of `name`, which an app before 1.0.3 does not send. It goes only with a
  /// name.
  public let nameRev: Int64?
  /// Said by a main device only: it keeps a linked device's report for a chat it has not moved to
  /// a mailbox yet, and takes it once it has.
  public let holdsUnmoved: Bool

  public init(
    rev: Int64, name: String? = nil, level: String? = nil, nameRev: Int64? = nil,
    holdsUnmoved: Bool = false
  ) {
    self.holdsUnmoved = holdsUnmoved
    self.rev = rev
    self.name = name
    self.level = level
    self.nameRev = nameRev
  }
}

/// One item of a `sync` body. The kinds linking owns (`contact`, `device-keys`, `lists`,
/// `snapshot`, `ask`, `answer`, `tokens`, `ring`, `unlink`, `account-delete`, `left`,
/// `closings-want`, `closings`) are kept as the object that came in, without its `t`.
public enum SyncItem: Sendable, Equatable {
  /// A message or control frame the sender wrote. `sentAt` is when a message left that device
  /// (epoch ms), where its clock started; nil where the item does not say.
  case sent(conv: String, inner: JSONObject, sentAt: Int64? = nil)
  case recv(conv: String, from: String, receivedAt: Int64, inner: JSONObject)
  /// `ids` are the wire ids of the messages just read, the newest last; nil from an app that does
  /// not name them.
  case read(conv: String, until: Int64, ids: [String]? = [])
  case conv(SyncConversationState)
  case localDelete(conv: String, ids: [String])
  case settings(SyncSettingsState)
  /// The account's own profile picture (`conv` nil), or the one the person chose for the contact of
  /// `conv`. No `jpeg` removes it.
  case picture(conv: String?, rev: Int64, jpeg: Data?)
  case linking(SyncKind, JSONObject)

  public var kind: SyncKind {
    switch self {
    case .sent: .sent
    case .recv: .recv
    case .read: .read
    case .conv: .conv
    case .localDelete: .localDelete
    case .settings: .settings
    case .picture: .picture
    case .linking(let kind, _): kind
    }
  }

  /// The chat the item is about, when it names one.
  public var conversationId: String? {
    switch self {
    case .sent(let conv, _, _), .recv(let conv, _, _, _), .read(let conv, _, _),
      .localDelete(let conv, _):
      conv
    case .conv(let state): state.conv
    case .picture(let conv, _, _): conv
    case .settings, .linking: nil
    }
  }

  static let fieldType = "t"
  static let fieldConv = "conv"
  static let fieldInner = "inner"
  static let fieldSentAt = "sent_at"

  /// The item as it goes in the `items` array.
  public func encoded() -> JSONObject {
    var json = JSONObject()
    json.put(Self.fieldType, kind.rawValue)
    switch self {
    case .sent(let conv, let inner, let sentAt):
      json.put(Self.fieldConv, conv)
      json.put(Self.fieldInner, inner)
      if let sentAt { json.put(Self.fieldSentAt, sentAt) }
    case .recv(let conv, let from, let receivedAt, let inner):
      json.put(Self.fieldConv, conv)
      json.put("from", from)
      json.put("received_at", receivedAt)
      json.put(Self.fieldInner, inner)
    case .read(let conv, let until, let ids):
      json.put(Self.fieldConv, conv)
      json.put("until", until)
      if let ids { json.put("ids", JSONArray(ids)) }
    case .conv(let state):
      json.put(Self.fieldConv, state.conv)
      json.put("rev", state.rev)
      json.put("mute_until", state.muteUntil)
      json.put("pinned", state.pinned)
      json.put("archived", state.archived)
      json.put("blocked", state.blocked)
      if let nickname = state.nickname { json.put("nickname", nickname) }
      if let shareAvatar = state.shareAvatar { json.put("share_avatar", shareAvatar) }
      if let unread = state.unread { json.put("unread", unread) }
    case .localDelete(let conv, let ids):
      json.put(Self.fieldConv, conv)
      json.put("ids", JSONArray(ids))
    case .settings(let state):
      json.put("rev", state.rev)
      if let name = state.name {
        json.put("name", name)
        if let nameRev = state.nameRev { json.put("name_rev", nameRev) }
      }
      if let level = state.level { json.put("level", level) }
      if state.holdsUnmoved { json.put("holds_unmoved", true) }
    case .picture(let conv, let rev, let jpeg):
      if let conv { json.put(Self.fieldConv, conv) }
      json.put("rev", rev)
      if let jpeg { json.put("jpeg", jpeg.base64EncodedString()) }
    case .linking(_, let body):
      for entry in body.entries { try? json.put(entry.name, entry.value) }
    }
    return json
  }

  /// The item `json` holds, or nil for a kind this build does not know or an item that lacks a
  /// member its kind needs.
  public static func decode(_ json: JSONObject) -> SyncItem? {
    guard let kind = json.optNonEmptyString(fieldType).flatMap(SyncKind.init(rawValue:)) else {
      return nil
    }
    switch kind {
    case .sent:
      guard let conv = json.optNonEmptyString(fieldConv), let inner = json.optJSONObject(fieldInner)
      else { return nil }
      let sentAt = json.optLong(fieldSentAt)
      return .sent(conv: conv, inner: inner, sentAt: sentAt > 0 ? sentAt : nil)
    case .recv:
      guard let conv = json.optNonEmptyString(fieldConv), let from = json.optNonEmptyString("from"),
        let inner = json.optJSONObject(fieldInner), json.has("received_at")
      else { return nil }
      return .recv(
        conv: conv, from: from, receivedAt: json.optLong("received_at"), inner: inner)
    case .read:
      guard let conv = json.optNonEmptyString(fieldConv), json.has("until") else { return nil }
      return decodeRead(json, conv: conv, until: json.optLong("until"))
    case .conv:
      guard let conv = json.optNonEmptyString(fieldConv), json.has("rev") else { return nil }
      return .conv(
        SyncConversationState(
          conv: conv, rev: json.optLong("rev"), muteUntil: json.optLong("mute_until"),
          pinned: json.optBoolean("pinned"), archived: json.optBoolean("archived"),
          blocked: json.optBoolean("blocked"),
          nickname: json.optNonEmptyString("nickname").map { String($0.prefix(SyncBody.maxText)) },
          shareAvatar: flag(json.opt("share_avatar")), unread: flag(json.opt("unread"))))
    case .localDelete:
      guard let conv = json.optNonEmptyString(fieldConv), let ids = json.optJSONArray("ids")
      else { return nil }
      return .localDelete(
        conv: conv,
        ids: (0..<min(ids.count, SyncBody.maxIds)).compactMap { ids.optNonEmptyString($0) })
    case .settings:
      guard json.has("rev") else { return nil }
      return .settings(
        SyncSettingsState(
          rev: json.optLong("rev"),
          name: json.optNonEmptyString("name").map { String($0.prefix(SyncBody.maxText)) },
          level: json.optNonEmptyString("level"), nameRev: revision(json.opt("name_rev")),
          holdsUnmoved: flag(json.opt("holds_unmoved")) == true))
    case .picture:
      return decodePicture(json)
    case .contact, .deviceKeys, .lists, .snapshot, .ask, .answer, .tokens, .ring, .unlink,
      .accountDelete, .left, .closingsWant, .closings:
      var body = JSONObject()
      for entry in json.entries where entry.name != fieldType {
        try? body.put(entry.name, entry.value)
      }
      return .linking(kind, body)
    }
  }
}

extension SyncItem {
  /// A boolean, or nil for anything else.
  private static func flag(_ value: JSONValue?) -> Bool? {
    if case .bool(let flag)? = value { flag } else { nil }
  }

  /// A number that is no negative one, or nil for anything else.
  private static func revision(_ value: JSONValue?) -> Int64? {
    let rev: Int64? =
      switch value {
      case .integer(let value): value
      case .double(let value): JavaText.toLong(value)
      default: nil
      }
    return rev.flatMap { $0 >= 0 ? $0 : nil }
  }

  /// Nil for one whose `conv` names no chat, which must not read as the account's own picture, and
  /// for a picture that is too large or no JPEG.
  private static func decodePicture(_ json: JSONObject) -> SyncItem? {
    let conv = json.has(fieldConv) ? json.optNonEmptyString(fieldConv) : nil
    guard !json.has(fieldConv) || conv != nil, let rev = revision(json.opt("rev")) else {
      return nil
    }
    switch json.opt("jpeg") {
    case nil, .null?:
      return .picture(conv: conv, rev: rev, jpeg: nil)
    case .string(let encoded)?:
      // Measured before it is decoded, so a huge string costs no allocation
      guard encoded.utf16.count <= ProfileCodec.maxAvatarBase64Length,
        let bytes = JavaBase64.decode(encoded), ProfileCodec.isAvatar(bytes)
      else { return nil }
      return .picture(conv: conv, rev: rev, jpeg: Data(bytes))
    default:
      return nil
    }
  }

  /// A `read` naming the newest of `wireIds`, the newest last, that it has room for: a peer chooses
  /// its ids, and they can be longer than ours.
  public static func read(conv: String, until: Int64, newestOf wireIds: [String]) -> SyncItem {
    var seen = Set<[UInt8]>()
    let distinct = wireIds.filter { seen.insert(Array($0.utf8)).inserted }
    var room = SyncBody.maxReadBytes - bytes(of: .read(conv: conv, until: until))
    var first = distinct.endIndex
    let lowest = max(0, distinct.count - SyncBody.maxIds)
    while first > lowest {
      // The id as JSON writes it, and the comma before it
      room -= bytes(of: distinct[first - 1]) + 1
      if room < 0 { break }
      first -= 1
    }
    return .read(conv: conv, until: until, ids: Array(distinct[first...]))
  }

  /// Ids that are no list, or more than an item may hold, count as not named: the read still stands
  /// up to its time.
  private static func decodeRead(_ json: JSONObject, conv: String, until: Int64) -> SyncItem {
    guard let array = json.optJSONArray("ids"), array.count <= SyncBody.maxIds else {
      return .read(conv: conv, until: until, ids: nil)
    }
    let named = SyncItem.read(
      conv: conv, until: until,
      ids: (0..<array.count).compactMap { array.optNonEmptyString($0) })
    return bytes(of: named) <= SyncBody.maxReadBytes
      ? named : .read(conv: conv, until: until, ids: nil)
  }

  private static func bytes(of item: SyncItem) -> Int {
    item.encoded().serialized()?.utf8.count ?? .max
  }

  private static func bytes(of id: String) -> Int {
    // Without the brackets of the array that holds it alone
    var array = JSONArray()
    array.put(.string(id))
    var object = JSONObject()
    object.put("i", array)
    return (object.serialized()?.utf8.count ?? .max) - #"{"i":[]}"#.utf8.count
  }
}

/// The body of a `navia/1.0/sync` frame: `{"items": [{"t": ...}]}`.
public enum SyncBody {
  public static let fieldItems = "items"

  /// The most items one frame is read for; the rest is ignored.
  public static let maxItems = 256

  /// The most wire ids one `local-delete` or `read` item holds.
  public static let maxIds = 500

  /// What one `read` item takes as JSON: one that waits long at Maximum still leaves in a frame
  /// with others.
  public static let maxReadBytes = 24 * 1024

  /// The longest nickname or name an item carries; a longer one is cut on the way in.
  public static let maxText = 256

  public static func encoded(_ items: [SyncItem]) -> JSONObject {
    var array = JSONArray()
    for item in items { array.put(.object(item.encoded())) }
    var body = JSONObject()
    body.put(fieldItems, array)
    return body
  }

  /// The items of `body` that are whole, in order. An item of a kind this build does not know, or
  /// that lacks a member, is left out, and the others are read.
  public static func decode(_ body: JSONValue?) -> [SyncItem] {
    guard let array = body?.objectValue?.optJSONArray(fieldItems) else { return [] }
    var items: [SyncItem] = []
    for index in 0..<min(array.count, maxItems) {
      if let object = array.optJSONObject(index), let item = SyncItem.decode(object) {
        items.append(item)
      }
    }
    return items
  }

  /// The DIDComm document of a `sync` frame from `from` to `to`, under a fresh id.
  public static func frameOf(
    _ items: [SyncItem], from: String, to: String, id: String = WireLimits.newID()
  ) -> String {
    ControlEnvelope.frame(.sync, body: encoded(items), from: from, to: to, id: id)
  }
}
