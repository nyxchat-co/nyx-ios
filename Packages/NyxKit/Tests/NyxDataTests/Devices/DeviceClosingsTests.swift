import Foundation
import NyxDomain
import NyxFoundation
import NyxPersistence
import NyxProtocol
import Testing

@testable import NyxData

/// `DeviceClosings`: which closings of a linked device the main device keeps, and what it asks for.
@Suite(.timeLimit(.minutes(1)))
struct DeviceClosingsTests {
  private static let device = OwnDeviceRecord(
    id: "d1", name: "Tablet", platform: "ios", main: false, linkOurDid: "did:our-link",
    linkPeerDid: "did:their-link")

  private let storage: TestDatabase
  private let devices: DeviceStore
  private let store: ClosingStore
  private let clock = ManualClock(wallMillis: 100_000_000)

  init() throws {
    storage = try TestDatabase()
    devices = storage.deviceStore
    store = ClosingStore(database: storage.database)
  }

  private func closings(outbox: SyncOutbox? = nil) -> DeviceClosings {
    DeviceClosings(
      devices: devices, closings: store, closer: FakeCloser(), accountDid: { "did:ours" },
      outbox: {
        guard let outbox else { preconditionFailure("nothing is sent") }
        return outbox
      }, clock: clock)
  }

  private func file(_ did: String, owner: String = "d1", root: String = "did:root") async throws {
    try await devices.putThisDevice(
      DeviceRecord(
        rootDid: root, deviceDid: did, ik: Data(repeating: 1, count: 32), ownerDeviceId: owner))
  }

  private func given(
    account: String? = nil, link: String? = nil, rows: [String] = []
  ) -> DidClosings {
    DidClosings(
      account: account.map(FakeCloser.closing), link: link.map(FakeCloser.closing),
      rows: rows.map(FakeCloser.closing))
  }

  private func held() async throws -> [String] {
    try await store.closings(ownDeviceId: "d1").map { "\($0.did) via \($0.via)" }
  }

  @Test("a closing is kept only for a DID that is the sending device's, with its socket")
  func kept() async throws {
    try await file("did:mine")
    try await file("did:others", owner: "d2")

    try await closings().take(
      from: Self.device,
      given(link: "did:their-link", rows: ["did:mine", "did:others", "did:unknown"]))
    // A link DID that is not the pair's is nobody's
    try await closings().take(from: Self.device, given(link: "did:another-link"))

    #expect(
      try await held() == ["did:mine via did:root", "did:their-link via did:our-link"])
  }

  @Test("the account's closing is one for a device, of a DID that is nothing else")
  func account() async throws {
    try await file("did:others", owner: "d2")

    // Neither the pair's DID nor a device's
    try await closings().take(from: Self.device, given(account: "did:their-link"))
    try await closings().take(from: Self.device, given(account: "did:others"))
    #expect(try await held().isEmpty)

    try await closings().take(from: Self.device, given(account: "did:account"))
    try await closings().take(from: Self.device, given(account: "did:second"))
    #expect(try await held() == ["did:account via did:ours"])

    // A report of the DID itself wins over it
    try await file("did:account")
    try await closings().take(from: Self.device, given(rows: ["did:account"]))
    #expect(try await held() == ["did:account via did:root"])
    #expect(try await store.closings(ownDeviceId: "d1").map(\.account) == [false])
  }

  @Test("a device whose closings are missing is asked for them once a day")
  func ask() async throws {
    try await devices.putOwnDevice(Self.device)
    try await file("did:mine")
    let queue = SyncStore(database: storage.database)
    let outbox = SyncOutbox(
      store: queue, devices: devices, conversations: storage.conversations,
      contacts: storage.contacts, wire: ScriptedControlWire(), draw: { $0.lowerBound },
      routes: LinkPairSyncRoutes(), clock: clock)
    let closings = closings(outbox: outbox)
    func asks() async throws -> Int {
      let waiting = try await queue.pending(deviceId: "d1")
      try await queue.clear(deviceId: "d1")
      return waiting.filter { $0.kind == SyncKind.closingsWant.rawValue }.count
    }

    try await closings.ask()
    #expect(try await asks() == 1)
    try await closings.ask()
    #expect(try await asks() == 0)
    clock.advance(by: .seconds(24 * 60 * 60))
    try await closings.ask()
    #expect(try await asks() == 1)

    // Every DID it is known by is covered: nothing more is asked
    try await closings.take(
      from: Self.device,
      given(account: "did:account", link: "did:their-link", rows: ["did:mine"]))
    clock.advance(by: .seconds(24 * 60 * 60))
    try await closings.ask()
    #expect(try await asks() == 0)
  }
}
