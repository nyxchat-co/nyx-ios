import Foundation
import NyxFoundation
import Testing

@testable import NyxProtocol

/// The link frames and the `sync` items of linking (navia's `docs/protocol.md`, 7.6 and 7.7).
struct LinkItemsTests {
  private static let spare = SpareBundle(
    otk: Data(repeating: 2, count: 32), kem: Data(repeating: 3, count: PeerBundle.kemBytes),
    caps: 0xA5)
  private static let key = Data(repeating: 7, count: 32)

  @Test("a link frame body reads back, and a name is cut to 64 characters")
  func linkBodiesRoundTrip() throws {
    let body = LinkBody(nonce: "n1", name: String(repeating: "a", count: 100))
    let read = try #require(LinkBody.decode(.object(body.encoded())))
    #expect(read == body)
    #expect(read.name.count == 64)
    #expect(LinkBody.decode(.object(JSONObject())) == nil)

    let accept = LinkAcceptBody(nonce: "n1", name: "Phone", platform: "ios")
    #expect(LinkAcceptBody.decode(.object(accept.encoded())) == accept)
    // `closings` is said only when it holds, and an app before 1.0.3 never says it
    #expect(accept.encoded().opt("closings") == nil && !accept.closings)
    let gives = LinkAcceptBody(nonce: "n1", name: "Phone", platform: "ios", closings: true)
    #expect(LinkAcceptBody.decode(.object(gives.encoded()))?.closings == true)
    #expect(LinkAcceptBody.decode(.object(LinkBody(nonce: "n1", name: "x").encoded())) == nil)
  }

  @Test("every linking item reads back as built")
  func itemsRoundTrip() throws {
    let chunk = SnapshotChunk(id: "s", seq: 3, last: true, data: Data([1, 2, 3]))
    #expect(LinkItems.snapshot(of: LinkItems.snapshot(chunk)) == chunk)

    let keys = DeviceKeys(
      root: "did:peer:r", did: "did:peer:d", ik: Self.key, mailbox: true,
      bundles: [DeviceKeyBundle(owner: "did:peer:d", peer: "did:peer:p", spare: Self.spare)])
    #expect(LinkItems.deviceKeys(of: LinkItems.deviceKeys(keys)) == keys)

    let lists = OwnLists(
      lists: [OwnList(root: "did:peer:r", blob: Data([9, 9]))],
      spares: [
        SpareHandOver(root: "did:peer:r", peer: "did:peer:p", ik: Self.key, spare: Self.spare)
      ])
    #expect(LinkItems.lists(of: LinkItems.lists(lists)) == lists)

    let ask = Ask(id: "a", op: Ask.showCode)
    #expect(LinkItems.ask(of: LinkItems.ask(ask)) == ask)
    let answer = Answer(id: "a", ok: true)
    #expect(LinkItems.answer(of: LinkItems.answer(answer)) == answer)
  }

  @Test("a long book of lists and spares is cut into items a receiver takes, in order")
  func chunksLists() throws {
    let lists = (0..<150).map {
      OwnList(root: "did:peer:r\($0)", blob: Data(repeating: 1, count: 6000))
    }
    let spares = (0..<80).map {
      SpareHandOver(root: "did:peer:r0", peer: "did:peer:p\($0)", ik: Self.key, spare: Self.spare)
    }

    let items = LinkItems.lists(chunked: OwnLists(lists: lists, spares: spares))

    let read = try items.map { try #require(LinkItems.lists(of: $0)) }
    #expect(read.flatMap(\.lists) == lists)
    #expect(read.flatMap(\.spares) == spares)
    for item in items {
      #expect(try #require(item.encoded().serialized()).utf8.count <= LinkItems.maxItemBytes + 200)
    }
  }

  @Test("a contact item reads back as built, and one with a foreign kind reads as nothing")
  func contactRoundTrips() throws {
    let record = #"{"t":"contacts","rows":[{"id":"c1","did":"did:peer:p"}]}"#
    let rows = [ContactRow(conv: "c1", kind: ContactRow.direct, name: "Ana", data: [record])]

    let read = try #require(LinkItems.contact(of: LinkItems.contact(rows)))

    #expect(read.map(\.conv) == ["c1"] && read.map(\.name) == ["Ana"])
    #expect(try JSONObject(parsing: read[0].data[0]) == JSONObject(parsing: record))
    let foreign = [ContactRow(conv: "c1", kind: "whistle", name: "x", data: [])]
    #expect(LinkItems.contact(of: LinkItems.contact(foreign)) == nil)
    #expect(LinkItems.contact(of: LinkItems.contact([])) == nil)
  }

  @Test("a book that fits is one item, and an empty one is none")
  func smallBookIsOneItem() {
    let one = OwnLists(lists: [OwnList(root: "did:peer:r", blob: Data([1]))], spares: [])

    #expect(LinkItems.lists(chunked: one) == [LinkItems.lists(one)])
    #expect(LinkItems.lists(chunked: OwnLists(lists: [], spares: [])).isEmpty)
  }

  @Test("an item of another kind or a malformed body reads as nothing")
  func refusesWrongShapes() {
    #expect(LinkItems.ask(of: LinkItems.bare(.unlink)) == nil)
    #expect(LinkItems.snapshot(of: LinkItems.bare(.snapshot)) == nil)
    let negative = SnapshotChunk(id: "s", seq: 5000, last: false, data: Data())
    #expect(LinkItems.snapshot(of: LinkItems.snapshot(negative)) == nil)
    let wrongOwner = DeviceKeys(
      root: "did:peer:r", did: "did:peer:d", ik: Self.key, mailbox: false,
      bundles: [DeviceKeyBundle(owner: "did:peer:other", peer: "did:peer:p", spare: Self.spare)])
    #expect(LinkItems.deviceKeys(of: LinkItems.deviceKeys(wrongOwner)) == nil)
  }

  @Test("a filled key report has one size, and reads back as built", arguments: [0, 1, 8])
  func reportsAreOneSize(members: Int) throws {
    let keys = DeviceKeys(
      root: "did:peer:r", did: "did:peer:d", ik: Self.key, mailbox: false,
      bundles: (0..<members).map {
        DeviceKeyBundle(owner: "did:peer:d", peer: "did:peer:p\($0)", spare: Self.spare)
      })
    let plain = LinkItems.deviceKeys(keys)
    let item = LinkItems.filled(plain)

    #expect((plain.encoded().serialized()?.utf8.count ?? 0) < LinkItems.reportBytes)
    #expect(item.encoded().serialized()?.utf8.count == LinkItems.reportBytes)
    #expect(LinkItems.deviceKeys(of: item) == keys)
  }

  @Test(
    "the next list version stays in range",
    arguments: [
      (nil as Int64?, 5 as UInt64, UInt32?.some(5)),
      (10 as Int64?, 7 as UInt64, UInt32?.some(17)),
      (Int64(UInt32.max) - 1, 9 as UInt64, nil),
    ])
  func nextVersion(last: Int64?, draw: UInt64, expected: UInt32?) {
    #expect(ListVersions.next(after: last, random: { _ in draw }) == expected)
  }

  @Test("a blob names its version in its header")
  func versionOfBlob() {
    #expect(ListVersions.of(Data([0x4E, 0x59, 0x58, 0x44, 1, 0, 0, 1, 2, 0])) == 258)
    #expect(ListVersions.of(Data([0x4E, 0x59])) == nil)
  }
}
