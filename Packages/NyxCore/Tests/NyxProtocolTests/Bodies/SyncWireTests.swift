import CryptoKit
import Foundation
import NyxFixtures
import Testing

@testable import NyxProtocol

/// `SyncWire` against `sync_v1.json`, the bodies navia's `docs/protocol.md` (7.7) fixes.
struct SyncWireTests {
  private static let pinnedSha256 =
    "dc794cae4cb8495ec1edf62988f42955f3f08b38d97e71892236a776938acb86"

  private static let stateSha256 =
    "58ea577f2b7aa8347978efbc63b1be082329d45df9e0ad6bb19280a7dbc367ac"

  private func fixtureItems(_ name: String = "sync_v1.json") throws -> [JSONObject] {
    let text = String(decoding: try Fixtures.data(name), as: UTF8.self)
    let root = try JSONObject(parsing: text)
    let items = try #require(
      root.optJSONObject("sync")?.optJSONObject("body")?.optJSONArray("items"))
    return (0..<items.count).compactMap { items.optJSONObject($0) }
  }

  private static func tree(_ object: JSONObject) throws -> NSDictionary {
    let data = Data(try #require(object.serialized()).utf8)
    return try #require(try JSONSerialization.jsonObject(with: data) as? NSDictionary)
  }

  @Test("the fixture is the bytes PROVENANCE.md pins")
  func pinned() throws {
    let digest = SHA256.hash(data: try Fixtures.data("sync_v1.json"))
    #expect(digest.map { String(format: "%02x", $0) }.joined() == Self.pinnedSha256)
    let provenance = String(decoding: try Fixtures.data("PROVENANCE.md"), as: UTF8.self)
    #expect(provenance.contains(Self.pinnedSha256))
  }

  @Test("what 1.0.3 added is read as Android writes it, and written back the same")
  func stateItems() throws {
    let digest = SHA256.hash(data: try Fixtures.data("sync_state_v1.json"))
    #expect(digest.map { String(format: "%02x", $0) }.joined() == Self.stateSha256)
    let provenance = String(decoding: try Fixtures.data("PROVENANCE.md"), as: UTF8.self)
    #expect(provenance.contains(Self.stateSha256))
    let objects = try fixtureItems("sync_state_v1.json")
    #expect(objects.count == 6)
    for object in objects {
      let item = try #require(SyncItem.decode(object), "\(object.optString("t"))")
      #expect(try Self.tree(item.encoded()) == Self.tree(object), "\(item.kind)")
    }
  }

  @Test("every item of the fixture decodes to its kind, and encodes back to the same object")
  func roundTrip() throws {
    let objects = try fixtureItems()
    // `picture` is the app's own kind, which navia's fixture does not hold
    #expect(objects.count == SyncKind.allCases.count - 1)
    for object in objects {
      let item = try #require(SyncItem.decode(object), "\(object.optString("t"))")
      #expect(item.kind.rawValue == object.optString("t"))
      #expect(try Self.tree(item.encoded()) == Self.tree(object), "\(item.kind)")
    }
  }

  @Test("a report of a mailbox says so, and one without the member is of none")
  func mailboxReport() throws {
    let text = String(decoding: try Fixtures.data("sync_v1.json"), as: UTF8.self)
    let marked = try #require(
      try JSONObject(parsing: text).optJSONObject("device_keys_mailbox"))
    let item = try #require(SyncItem.decode(marked))
    let keys = try #require(LinkItems.deviceKeys(of: item))
    #expect(keys.mailbox)
    #expect(try Self.tree(LinkItems.deviceKeys(keys).encoded()) == Self.tree(marked))

    let unmarked = DeviceKeys(
      root: keys.root, did: keys.did, ik: keys.ik, mailbox: false,
      bundles: keys.bundles)
    #expect(!LinkItems.deviceKeys(unmarked).encoded().has("mailbox"))
  }

  @Test("the contact item of the fixture reads as a chat with its rows record, and writes back")
  func contactItem() throws {
    let object = try #require(try fixtureItems().first { $0.optString("t") == "contact" })
    let item = try #require(SyncItem.decode(object))

    let rows = try #require(LinkItems.contact(of: item))

    #expect(rows.count == 1 && rows[0].kind == ContactRow.direct && rows[0].name == "Ana")
    #expect(rows[0].conv == object.optJSONArray("rows")?.optJSONObject(0)?.optString("conv"))
    #expect(rows[0].data.count == 1)
    #expect(try JSONObject(parsing: rows[0].data[0]).optString("t") == "conversations")
    #expect(try Self.tree(LinkItems.contact(rows).encoded()) == Self.tree(object))
  }

  @Test(
    "who may send each kind",
    arguments: [
      (SyncKind.sent, SyncSender.any), (.recv, .main), (.read, .any), (.conv, .any),
      (.localDelete, .any), (.settings, .any), (.picture, .any), (.contact, .any),
      (.deviceKeys, .linked),
      (.lists, .main), (.snapshot, .main), (.ask, .linked), (.answer, .main), (.tokens, .main),
      (.ring, .main), (.unlink, .main), (.accountDelete, .main),
      (.left, .linked), (.closingsWant, .main), (.closings, .linked),
    ])
  func senders(kind: SyncKind, sender: SyncSender) {
    #expect(kind.sender == sender)
  }

  @Test(
    "a report carries its closing, and closings are read up to 64 rows, each no longer than one")
  func closings() throws {
    let close = Data("close".utf8)
    let keys = DeviceKeys(
      root: "did:peer:root", did: "did:peer:mine", ik: Data(count: 32), mailbox: false, bundles: [],
      close: close)
    #expect(LinkItems.deviceKeys(of: LinkItems.deviceKeys(keys))?.close == close)

    let full = DidClosings(account: close, link: nil, rows: Array(repeating: close, count: 64))
    #expect(LinkItems.closings(of: LinkItems.closings(full)) == full)
    let tooMany = DidClosings(account: nil, link: nil, rows: Array(repeating: close, count: 65))
    #expect(LinkItems.closings(of: LinkItems.closings(tooMany)) == nil)

    // One that is too long for a closing, or no text, is left out and the others are read
    let long = String(repeating: "A", count: 1_501)
    let read = try #require(
      SyncItem.decode(
        try JSONObject(parsing: #"{"t":"closings","link":7,"rows":["\#(long)","Y2xvc2U"]}"#))
    )
    #expect(LinkItems.closings(of: read) == DidClosings(account: nil, link: nil, rows: [close]))
  }

  @Test(
    "a name says when it was chosen, as a number that is not negative, and only with a name",
    arguments: [
      (#""name":"Ana","name_rev":5"#, Int64?(5)), (#""name":"Ana","name_rev":0"#, 0),
      (#""name":"Ana","name_rev":-1"#, nil), (#""name":"Ana","name_rev":"5""#, nil),
      (#""name":"Ana""#, nil),
    ])
  func nameRevision(members: String, rev: Int64?) throws {
    let object = try JSONObject(parsing: #"{"t":"settings","rev":1,\#(members)}"#)
    guard case .settings(let state)? = SyncItem.decode(object) else {
      Issue.record("no settings item")
      return
    }
    #expect(state.nameRev == rev)
    #expect(
      SyncItem.settings(SyncSettingsState(rev: 1, level: "medium", nameRev: 5)).encoded()
        .serialized() == #"{"t":"settings","rev":1,"level":"medium"}"#)
  }

  @Test(
    "only a holds_unmoved that is true says the main device keeps reports",
    arguments: [
      (#""holds_unmoved":true"#, true), (#""holds_unmoved":false"#, false),
      (#""holds_unmoved":"true""#, false), (#""holds_unmoved":1"#, false), ("", false),
    ])
  func holdsUnmoved(members: String, holds: Bool) throws {
    let comma = members.isEmpty ? "" : ","
    let object = try JSONObject(parsing: #"{"t":"settings","rev":1\#(comma)\#(members)}"#)
    guard case .settings(let state)? = SyncItem.decode(object) else {
      Issue.record("no settings item")
      return
    }
    #expect(state.holdsUnmoved == holds)
    #expect(SyncItem.settings(state).encoded().has("holds_unmoved") == holds)
  }

  @Test(
    "a picture that is too large or no JPEG, and one of a chat that is not named, refuse their item",
    arguments: [
      (#""jpeg":"/9j/2Q==""#, true), ("", true), (#""jpeg":null"#, true),
      (#""jpeg":"not base64""#, false), (#""jpeg":"AAAA""#, false), (#""jpeg":5"#, false),
      (#""conv":"","jpeg":"/9j/2Q==""#, false), (#""conv":null"#, false),
    ])
  func picture(members: String, read: Bool) throws {
    let comma = members.isEmpty ? "" : ","
    let object = try JSONObject(parsing: #"{"t":"picture","rev":1\#(comma)\#(members)}"#)
    #expect((SyncItem.decode(object) != nil) == read)
  }

  @Test("the largest picture that may travel is read, and one byte more is not")
  func largestPicture() throws {
    func item(_ bytes: Int) -> SyncItem {
      let jpeg = Data([0xFF, 0xD8, 0xFF] + [UInt8](repeating: 1, count: bytes - 3))
      return .picture(conv: "c", rev: 1, jpeg: jpeg)
    }
    #expect(SyncItem.decode(item(32_768).encoded()) == item(32_768))
    #expect(SyncItem.decode(item(32_769).encoded()) == nil)
  }

  @Test("an unknown kind and an item that lacks a member are skipped, the others are read")
  func skipsWhatIsNotWhole() throws {
    let body = try JSONObject(
      parsing: """
        {"items":[{"t":"future"},{"t":"read","conv":"c"},{"t":"read","conv":"c","until":5},\
        {"conv":"c"}]}
        """)
    let items = SyncBody.decode(.object(body))
    #expect(items == [.read(conv: "c", until: 5, ids: nil)])
  }

  @Test("a read keeps the newest ids that fit the item, by number and by bytes")
  func readKeepsTheNewestIds() throws {
    func ids(_ item: SyncItem) throws -> [String] {
      guard case .read(_, _, let ids) = item else {
        Issue.record("not a read")
        return []
      }
      return try #require(ids)
    }
    let many = (0..<600).map { "m\($0)" }
    #expect(
      try ids(.read(conv: "c", until: 1, newestOf: many + ["m599"])) == Array(many.suffix(500)))

    let long = (0..<200).map { "\($0)" + String(repeating: "/", count: 100) }
    let item = SyncItem.read(conv: "c", until: 1, newestOf: long)
    let kept = try ids(item)
    let bytes = try #require(item.encoded().serialized()).utf8.count
    // A slash takes two bytes on the wire, and one more id would not fit
    #expect(bytes <= SyncBody.maxReadBytes && bytes > SyncBody.maxReadBytes - 250)
    #expect(kept.count < 200 && kept == Array(long.suffix(kept.count)))
  }

  @Test(
    "ids that are missing, no list or over a limit leave the read standing up to its time",
    arguments: [
      #"{"t":"read","conv":"c","until":9}"#,
      #"{"t":"read","conv":"c","until":9,"ids":"m1"}"#,
      #"{"t":"read","conv":"c","until":9,"ids":["#
        + Array(repeating: "\"a\"", count: 501).joined(separator: ",") + "]}",
      #"{"t":"read","conv":"c","until":9,"ids":[""#
        + String(repeating: "a", count: 24 * 1024) + #""]}"#,
    ])
  func readWithoutUsableIds(text: String) throws {
    let item = SyncItem.decode(try JSONObject(parsing: text))

    #expect(item == .read(conv: "c", until: 9, ids: nil))
  }
}
