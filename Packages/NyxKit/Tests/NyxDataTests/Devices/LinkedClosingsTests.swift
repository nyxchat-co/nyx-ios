import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxData
@testable import NyxPersistence

/// What a linked device answers `closings-want` with. nyx-android's `LinkedClosingsTest`.
@Suite(.timeLimit(.minutes(1)))
struct LinkedClosingsTests {
  private static let main = OwnDeviceRecord(
    id: "d1", name: "Phone", platform: "ios", main: true, linkOurDid: "did:peer:l-ours",
    linkPeerDid: "did:peer:l-peer")

  private let db: TestDatabase
  private let queue: SyncStore
  private let outbox: SyncOutbox

  init() throws {
    db = try TestDatabase()
    queue = SyncStore(database: db.database)
    outbox = SyncOutbox(
      store: queue, devices: db.deviceStore, conversations: db.conversations,
      contacts: db.contacts, wire: ScriptedControlWire(), draw: { $0.lowerBound },
      clock: ManualClock(wallMillis: 10_000))
  }

  private var closings: LinkedClosings {
    LinkedClosings(
      store: db.deviceStore, queue: queue, accountDid: { "did:peer:account" },
      closer: FakeCloser(), outbox: outbox)
  }

  private func made(_ number: Int) async throws {
    try await db.deviceStore.putThisDevice(
      DeviceRecord(
        rootDid: "did:peer:root\(number)", deviceDid: "did:peer:mine\(number)", ik: Data([1]),
        thisDevice: true),
      telling: [], madeFor: "c\(number)")
  }

  private func queued() async throws -> [JSONObject] {
    try await queue.pending(deviceId: "d1").map { try JSONObject(parsing: $0.body) }
  }

  private func answers() async throws -> [DidClosings] {
    try await queued().compactMap { SyncItem.decode($0).flatMap(LinkItems.closings(of:)) }
  }

  @Test("the account, the link and every DID of this device, 64 to an item")
  func everything() async throws {
    try await db.deviceStore.putOwnDevice(Self.main)
    for number in 0..<65 { try await made(number) }

    try await closings.answer(from: Self.main)

    let parts = try await answers()
    #expect(parts.map(\.rows.count) == [64, 1])
    #expect(parts.allSatisfy { $0.account == FakeCloser.closing("did:peer:account") })
    #expect(parts.allSatisfy { $0.link == FakeCloser.closing("did:peer:l-ours") })
    let expected = Set((0..<65).map { FakeCloser.closing("did:peer:mine\($0)") })
    #expect(Set(parts.flatMap(\.rows)) == expected)
  }

  @Test("while an answer waits, no second one is queued")
  func oneAnswer() async throws {
    try await db.deviceStore.putOwnDevice(Self.main)
    try await closings.answer(from: Self.main)
    try await made(1)

    try await closings.answer(from: Self.main)

    #expect(try await answers().count == 1)
  }

  @Test("only the main device is answered")
  func notALinkedDevice() async throws {
    try await db.deviceStore.putOwnDevice(Self.main)
    var other = Self.main
    other.main = false

    try await closings.answer(from: other)

    #expect(try await queued().isEmpty)
  }

  @Test("a report that waits without a closing is given one, and keeps its time")
  func waitingReport() async throws {
    try await db.deviceStore.putOwnDevice(Self.main)
    var report = LinkItems.deviceKeys(
      DeviceKeys(
        root: "did:peer:root", did: "did:peer:mine", ik: Data(count: 32), mailbox: false,
        bundles: [])
    ).encoded()
    report.put("kept_report_at", Int64(99))
    try await queue.enqueue(
      deviceId: "d1", kind: SyncKind.deviceKeys.rawValue, conversationId: nil,
      body: #require(report.serialized()), now: 1, replacing: false)

    try await closings.answer(from: Self.main)

    let row = try #require(try await queued().first { $0.optString("t") == "device-keys" })
    #expect(row.optString("close") == Base64Url.encode(FakeCloser.closing("did:peer:mine")))
    #expect(row.optLong("kept_report_at") == 99)
  }
}
