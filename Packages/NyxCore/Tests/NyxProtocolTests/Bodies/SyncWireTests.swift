import CryptoKit
import Foundation
import NyxFixtures
import Testing

@testable import NyxProtocol

/// `SyncWire` against `sync_v1.json`, the bodies navia's `docs/protocol.md` (7.7) fixes.
struct SyncWireTests {
  private static let pinnedSha256 =
    "bc9abc048224db7a0ebf0b5f1a50025bb2ff9fbf51647f58f6c772723994d266"

  private func fixtureItems() throws -> [JSONObject] {
    let text = String(decoding: try Fixtures.data("sync_v1.json"), as: UTF8.self)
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

  @Test("every item of the fixture decodes to its kind, and encodes back to the same object")
  func roundTrip() throws {
    let objects = try fixtureItems()
    #expect(objects.count == SyncKind.allCases.count)
    for object in objects {
      let item = try #require(SyncItem.decode(object), "\(object.optString("t"))")
      #expect(item.kind.rawValue == object.optString("t"))
      #expect(try Self.tree(item.encoded()) == Self.tree(object), "\(item.kind)")
    }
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
      (.localDelete, .any), (.settings, .any), (.contact, .any), (.deviceKeys, .linked),
      (.lists, .main), (.snapshot, .main), (.ask, .linked), (.answer, .main), (.tokens, .main),
      (.ring, .main), (.unlink, .main), (.accountDelete, .main),
      (.left, .linked),
    ])
  func senders(kind: SyncKind, sender: SyncSender) {
    #expect(kind.sender == sender)
  }

  @Test("an unknown kind and an item that lacks a member are skipped, the others are read")
  func skipsWhatIsNotWhole() throws {
    let body = try JSONObject(
      parsing: """
        {"items":[{"t":"future"},{"t":"read","conv":"c"},{"t":"read","conv":"c","until":5},\
        {"conv":"c"}]}
        """)
    let items = SyncBody.decode(.object(body))
    #expect(items == [.read(conv: "c", until: 5)])
  }
}
