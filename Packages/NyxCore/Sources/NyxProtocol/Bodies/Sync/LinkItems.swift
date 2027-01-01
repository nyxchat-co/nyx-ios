import Foundation
import NyxFoundation

/// A piece of the archive the main device sends a new device, in order (`seq` from 0, `last` on
/// the final one).
public struct SnapshotChunk: Sendable, Equatable, CustomStringConvertible {
  public let id: String
  public let seq: Int
  public let last: Bool
  public let data: Data

  public init(id: String, seq: Int, last: Bool, data: Data) {
    self.id = id
    self.seq = seq
    self.last = last
    self.data = data
  }

  public var description: String { "SnapshotChunk(seq=\(seq), last=\(last))" }
}

/// A bundle of the device `owner`, for the peer root `peer` to start a session to it from.
public struct DeviceKeyBundle: Sendable, Equatable, CustomStringConvertible {
  public let owner: String
  public let peer: String
  public let spare: SpareBundle

  public init(owner: String, peer: String, spare: SpareBundle) {
    self.owner = owner
    self.peer = peer
    self.spare = spare
  }

  public var description: String { "DeviceKeyBundle([REDACTED])" }
}

/// What a linked device tells the main device of the DID it minted under our `root`: the DID, its
/// identity key, the bundles the peers start a session from and `close`, the closing of the DID
/// (navia's `docs/protocol.md`, 5.15), which an app before 1.0.3 does not send. `mailbox` says the
/// DID is one, and is absent from the item otherwise: the main device keeps only such a report
/// until its chat has moved.
public struct DeviceKeys: Sendable, Equatable, CustomStringConvertible {
  public let root: String
  public let did: String
  public let ik: Data
  public let mailbox: Bool
  public let bundles: [DeviceKeyBundle]
  public let close: Data?

  public init(
    root: String, did: String, ik: Data, mailbox: Bool, bundles: [DeviceKeyBundle],
    close: Data? = nil
  ) {
    self.root = root
    self.did = did
    self.ik = ik
    self.mailbox = mailbox
    self.bundles = bundles
    self.close = close
  }

  public var description: String { "DeviceKeys([REDACTED])" }
}

/// The closings a linked device gives the main device: of its account DID, of its link DID of the
/// pair and, in `rows`, of DIDs it minted under our roots. One that is no bytes is left out.
public struct DidClosings: Sendable, Equatable, CustomStringConvertible {
  public let account: Data?
  public let link: Data?
  public let rows: [Data]

  public init(account: Data?, link: Data?, rows: [Data]) {
    self.account = account
    self.link = link
    self.rows = rows
  }

  public var description: String { "DidClosings(rows=\(rows.count))" }
}

/// The signed list of one of our roots, as the main device signed it.
public struct OwnList: Sendable, Equatable, CustomStringConvertible {
  public let root: String
  public let blob: Data

  public init(root: String, blob: Data) {
    self.root = root
    self.blob = blob
  }

  public var description: String { "OwnList([REDACTED])" }
}

/// A spare the main device holds from the peer root `peer` for our `root`, with the identity key
/// it pinned for it.
public struct SpareHandOver: Sendable, Equatable, CustomStringConvertible {
  public let root: String
  public let peer: String
  public let ik: Data
  public let spare: SpareBundle

  public init(root: String, peer: String, ik: Data, spare: SpareBundle) {
    self.root = root
    self.peer = peer
    self.ik = ik
    self.spare = spare
  }

  public var description: String { "SpareHandOver([REDACTED])" }
}

/// The `lists` item: the signed lists of our roots and the spares the main device hands over.
public struct OwnLists: Sendable, Equatable, CustomStringConvertible {
  public let lists: [OwnList]
  public let spares: [SpareHandOver]

  public init(lists: [OwnList], spares: [SpareHandOver]) {
    self.lists = lists
    self.spares = spares
  }

  public var description: String { "OwnLists(lists=\(lists.count), spares=\(spares.count))" }
}

/// A chat made after linking, as the `contact` item carries it: the chat, its kind, its name and the
/// rows of the tables it lives in, one rows record (`RowCodec`) of JSON text each.
public struct ContactRow: Sendable, Equatable, CustomStringConvertible {
  public static let direct = "direct"
  public static let group = "group"

  public let conv: String
  public let kind: String
  public let name: String
  public let data: [String]

  public init(conv: String, kind: String, name: String, data: [String]) {
    self.conv = conv
    self.kind = kind
    self.name = name
    self.data = data
  }

  public var description: String { "ContactRow(kind=\(kind))" }
}

/// What a linked device asks the main device to do with a root: `show-code`, `take-code`,
/// `create-group`, `accept-group` or `invite-group`.
public struct Ask: Sendable, Equatable, CustomStringConvertible {
  public static let showCode = "show-code"
  public static let takeCode = "take-code"
  public static let createGroup = "create-group"
  public static let acceptGroup = "accept-group"
  /// Invites contacts into a group that exists. An older main device answers `unsupported`.
  public static let inviteGroup = "invite-group"
  /// Not in the fixed table of navia's `docs/protocol.md`, 7.7: the optional history transfer,
  /// answered with the QR text of a LAN transfer in link mode (`result {"qr"}`). An older main
  /// device answers `unsupported`.
  public static let history = "history"
  /// A linked device asks for the list of the chat `conv` to leave now: its person writes to, or
  /// calls, a contact that does not know it yet. A main device that does not know the word answers
  /// `unsupported`.
  public static let announce = "announce"

  public let id: String
  public let op: String
  public let args: JSONObject

  public init(id: String, op: String, args: JSONObject = JSONObject()) {
    self.id = id
    self.op = op
    self.args = args
  }

  public var description: String { "Ask(op=\(op))" }
}

/// The main device's answer to an `Ask`.
public struct Answer: Sendable, Equatable, CustomStringConvertible {
  public let id: String
  public let ok: Bool
  public let result: JSONObject

  public init(id: String, ok: Bool, result: JSONObject = JSONObject()) {
    self.id = id
    self.ok = ok
    self.result = result
  }

  public var description: String { "Answer(ok=\(ok))" }
}

/// The bodies of the `sync` items that belong to linking (navia's `docs/protocol.md`, 7.7):
/// `snapshot`, `device-keys`, `closings`, `lists`, `ask`, `answer`, `unlink` and
/// `account-delete`. Each is
/// written as a `SyncItem.linking` and read back from one; anything that is not exactly the shape
/// is nil and dropped.
public enum LinkItems {
  /// Bytes of the archive in one chunk: 32 KiB, which crosses three base64 layers and stays far
  /// from the onion limit (7.7).
  public static let chunkBytes = 32 * 1024

  /// The most bundles one `device-keys` item holds; a group of more members sends several.
  public static let maxBundles = 8

  /// What the text of a `device-keys` item is filled to, with a member `pad` no reader takes: its
  /// size would otherwise tell how many members a group has.
  public static let reportBytes = 32 * 1024

  /// The most chats one `contact` item holds, and the most rows records one chat has.
  public static let maxContactRows = 16
  public static let maxContactRecords = 8

  /// The most signed lists and spares one `lists` item holds.
  public static let maxEntries = 64

  /// The text one `lists` item may add up to: two largest lists, or a dozen spares. A frame holds
  /// several items and stays far from the onion limit (7.7).
  public static let maxItemBytes = 20 * 1024

  /// The largest list blob an item may carry: four devices of up to 2048 bytes of DID each, and
  /// the rest.
  public static let maxListBytes = 9_000

  /// The most rows one `closings` item holds; a device with more sends more items.
  public static let maxClosings = 64

  /// The longest closing read, in base64url characters: one of a DID of 1000 bytes has 1428.
  private static let maxClosingChars = 1500

  /// The member of a `device-keys` item that carries the closing of its DID.
  private static let close = "close"

  private static let maxId = 64
  private static let maxChunks = 4096

  public static func snapshot(_ chunk: SnapshotChunk) -> SyncItem {
    var body = JSONObject()
    body.put("id", chunk.id)
    body.put("seq", Int64(chunk.seq))
    body.put("last", chunk.last)
    body.put("data", Base64Url.encode(chunk.data))
    return .linking(.snapshot, body)
  }

  public static func snapshot(of item: SyncItem) -> SnapshotChunk? {
    guard let body = body(of: item, .snapshot), let id = body.optNonEmptyString("id"),
      id.utf8.count <= maxId, body.has("seq"), body.has("last"),
      let data = Base64Url.decode(body.optString("data"))
    else { return nil }
    let seq = body.optLong("seq", fallback: -1)
    guard (0..<Int64(maxChunks)).contains(seq) else { return nil }
    return SnapshotChunk(id: id, seq: Int(seq), last: body.optBoolean("last"), data: data)
  }

  public static func deviceKeys(_ keys: DeviceKeys) -> SyncItem {
    var body = JSONObject()
    body.put("root", keys.root)
    body.put("did", keys.did)
    body.put("ik", Base64Url.encode(keys.ik))
    if keys.mailbox { body.put("mailbox", true) }
    var bundles = JSONArray()
    for bundle in keys.bundles {
      var entry = bundle.spare.encoded()
      entry.put("owner", bundle.owner)
      entry.put("peer", bundle.peer)
      bundles.put(.object(entry))
    }
    body.put("bundles", bundles)
    if let closing = keys.close { body.put(close, Base64Url.encode(closing)) }
    return .linking(.deviceKeys, body)
  }

  /// `report`, the object of a queued `device-keys` item, with the closing of its DID.
  public static func withClosing(_ report: JSONObject, _ closing: Data) -> JSONObject {
    var with = report
    with.put(close, Base64Url.encode(closing))
    return with
  }

  /// `report`, a `device-keys` or `closings` item, filled to `reportBytes`; a larger one, and any
  /// other item, as it is.
  public static func filled(_ report: SyncItem) -> SyncItem {
    guard case .linking(let kind, let body) = report, isReport(kind) else { return report }
    return .linking(kind, padded(kind, body))
  }

  /// Whether an item of `kind` is a report of a linked device's own DIDs: its keys, or their
  /// closings.
  public static func isReport(_ kind: SyncKind) -> Bool {
    kind == .deviceKeys || kind == .closings
  }

  private static func padded(_ kind: SyncKind, _ body: JSONObject) -> JSONObject {
    var filled = body
    filled.put("pad", "")
    let size = SyncItem.linking(kind, filled).encoded().serialized()?.utf8.count
    guard let size, size < reportBytes else { return body }
    filled.put("pad", String(repeating: "0", count: reportBytes - size))
    return filled
  }

  public static func deviceKeys(of item: SyncItem) -> DeviceKeys? {
    guard let body = body(of: item, .deviceKeys), let root = did(body, "root"),
      let did = did(body, "did"), let ik = key(body, "ik")
    else { return nil }
    let array = body.optJSONArray("bundles") ?? JSONArray()
    guard array.count <= maxBundles else { return nil }
    var bundles: [DeviceKeyBundle] = []
    for index in 0..<array.count {
      guard let entry = array.optJSONObject(index), entry.optString("owner") == did,
        let peer = Self.did(entry, "peer"), let spare = SpareBundle.decode(entry)
      else { return nil }
      bundles.append(DeviceKeyBundle(owner: did, peer: peer, spare: spare))
    }
    return DeviceKeys(
      root: root, did: did, ik: ik, mailbox: body.optBoolean("mailbox"), bundles: bundles,
      close: closing(body.opt(close)))
  }

  public static func closings(_ value: DidClosings) -> SyncItem {
    var body = JSONObject()
    if let account = value.account { body.put("account", Base64Url.encode(account)) }
    if let link = value.link { body.put("link", Base64Url.encode(link)) }
    var rows = JSONArray()
    for row in value.rows { rows.put(.string(Base64Url.encode(row))) }
    body.put("rows", rows)
    return .linking(.closings, body)
  }

  public static func closings(of item: SyncItem) -> DidClosings? {
    guard let body = body(of: item, .closings) else { return nil }
    let rows = body.optJSONArray("rows") ?? JSONArray()
    guard rows.count <= maxClosings else { return nil }
    return DidClosings(
      account: closing(body.opt("account")), link: closing(body.opt("link")),
      rows: (0..<rows.count).compactMap { closing(rows[$0]) })
  }

  private static func closing(_ value: JSONValue?) -> Data? {
    guard case .string(let text)? = value, text.utf16.count <= maxClosingChars else { return nil }
    return Base64Url.decode(text)
  }

  public static func lists(_ value: OwnLists) -> SyncItem {
    var body = JSONObject()
    var lists = JSONArray()
    for list in value.lists { lists.put(.object(listEntry(list))) }
    body.put("lists", lists)
    var spares = JSONArray()
    for spare in value.spares { spares.put(.object(spareEntry(spare))) }
    body.put("spares", spares)
    return .linking(.lists, body)
  }

  /// `value` as the `lists` items a receiver takes: none holds more than `maxEntries` lists or
  /// spares, or more than `maxItemBytes` of text, and the lists come before the spares.
  public static func lists(chunked value: OwnLists) -> [SyncItem] {
    var chunks: [OwnLists] = []
    var lists: [OwnList] = []
    var spares: [SpareHandOver] = []
    var bytes = 0
    func close() {
      if lists.isEmpty && spares.isEmpty { return }
      chunks.append(OwnLists(lists: lists, spares: spares))
      lists = []
      spares = []
      bytes = 0
    }
    func fits(_ size: Int) -> Bool {
      lists.count + spares.count < maxEntries && bytes + size <= maxItemBytes
    }
    for list in value.lists {
      let size = listEntry(list).serialized()?.utf8.count ?? maxItemBytes
      if !fits(size) { close() }
      lists.append(list)
      bytes += size
    }
    for spare in value.spares {
      let size = spareEntry(spare).serialized()?.utf8.count ?? maxItemBytes
      if !fits(size) { close() }
      spares.append(spare)
      bytes += size
    }
    close()
    return chunks.map { Self.lists($0) }
  }

  private static func listEntry(_ list: OwnList) -> JSONObject {
    var entry = JSONObject()
    entry.put("root", list.root)
    entry.put("list", Base64Url.encode(list.blob))
    return entry
  }

  private static func spareEntry(_ spare: SpareHandOver) -> JSONObject {
    var entry = spare.spare.encoded()
    entry.put("root", spare.root)
    entry.put("peer", spare.peer)
    entry.put("ik", Base64Url.encode(spare.ik))
    return entry
  }

  public static func lists(of item: SyncItem) -> OwnLists? {
    guard let body = body(of: item, .lists), let lists = body.optJSONArray("lists") else {
      return nil
    }
    let spares = body.optJSONArray("spares") ?? JSONArray()
    guard lists.count <= maxEntries, spares.count <= maxEntries else { return nil }
    var readLists: [OwnList] = []
    for index in 0..<lists.count {
      guard let entry = lists.optJSONObject(index), let root = did(entry, "root"),
        let blob = Base64Url.decode(entry.optString("list")),
        (1...maxListBytes).contains(blob.count)
      else { return nil }
      readLists.append(OwnList(root: root, blob: blob))
    }
    var readSpares: [SpareHandOver] = []
    for index in 0..<spares.count {
      guard let entry = spares.optJSONObject(index), let root = did(entry, "root"),
        let peer = did(entry, "peer"), let ik = key(entry, "ik"),
        let spare = SpareBundle.decode(entry)
      else { return nil }
      readSpares.append(SpareHandOver(root: root, peer: peer, ik: ik, spare: spare))
    }
    return OwnLists(lists: readLists, spares: readSpares)
  }

  public static func contact(_ rows: [ContactRow]) -> SyncItem {
    var entries = JSONArray()
    for row in rows {
      var entry = JSONObject()
      entry.put("conv", row.conv)
      entry.put("kind", row.kind)
      entry.put("name", row.name)
      var data = JSONArray()
      for record in row.data {
        if let object = try? JSONObject(parsing: record) { data.put(.object(object)) }
      }
      entry.put("data", data)
      entries.put(.object(entry))
    }
    var body = JSONObject()
    body.put("rows", entries)
    return .linking(.contact, body)
  }

  public static func contact(of item: SyncItem) -> [ContactRow]? {
    guard let body = body(of: item, .contact), let array = body.optJSONArray("rows"),
      (1...maxContactRows).contains(array.count)
    else { return nil }
    var rows: [ContactRow] = []
    for index in 0..<array.count {
      guard let entry = array.optJSONObject(index), let conv = entry.optNonEmptyString("conv"),
        let kind = entry.optNonEmptyString("kind"),
        kind == ContactRow.direct || kind == ContactRow.group
      else { return nil }
      let data = entry.optJSONArray("data") ?? JSONArray()
      guard data.count <= maxContactRecords else { return nil }
      var records: [String] = []
      for record in 0..<data.count {
        guard let object = data.optJSONObject(record), let text = object.serialized() else {
          return nil
        }
        records.append(text)
      }
      rows.append(
        ContactRow(conv: conv, kind: kind, name: entry.optString("name"), data: records))
    }
    return rows
  }

  public static func ask(_ value: Ask) -> SyncItem {
    var body = JSONObject()
    body.put("id", value.id)
    body.put("op", value.op)
    body.put("args", value.args)
    return .linking(.ask, body)
  }

  public static func ask(of item: SyncItem) -> Ask? {
    guard let body = body(of: item, .ask), let id = body.optNonEmptyString("id"),
      id.utf8.count <= maxId, let op = body.optNonEmptyString("op"), op.utf8.count <= maxId
    else { return nil }
    return Ask(id: id, op: op, args: body.optJSONObject("args") ?? JSONObject())
  }

  public static func answer(_ value: Answer) -> SyncItem {
    var body = JSONObject()
    body.put("id", value.id)
    body.put("ok", value.ok)
    body.put("result", value.result)
    return .linking(.answer, body)
  }

  public static func answer(of item: SyncItem) -> Answer? {
    guard let body = body(of: item, .answer), let id = body.optNonEmptyString("id"),
      id.utf8.count <= maxId, case .bool(let ok)? = body.opt("ok")
    else { return nil }
    return Answer(id: id, ok: ok, result: body.optJSONObject("result") ?? JSONObject())
  }

  /// An item that carries nothing but its kind: `unlink`, `account-delete` or `left`.
  public static func bare(_ kind: SyncKind) -> SyncItem {
    .linking(kind, JSONObject())
  }

  private static func body(of item: SyncItem, _ kind: SyncKind) -> JSONObject? {
    guard case .linking(let found, let body) = item, found == kind else { return nil }
    return body
  }

  private static func did(_ object: JSONObject, _ name: String) -> String? {
    object.optNonEmptyString(name).flatMap { $0.hasPrefix("did:") ? $0 : nil }
  }

  private static func key(_ object: JSONObject, _ name: String) -> Data? {
    PeerBundle.key(object, name, PeerBundle.keyBytes)
  }
}
