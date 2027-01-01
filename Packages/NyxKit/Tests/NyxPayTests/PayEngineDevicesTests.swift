import Foundation
import NyxDomain
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxPay

private final class FakeDevices: PayDevices {
  private let state = OSAllocatedUnfairLock(initialState: [String: [SyncItem]]())
  let main: Bool
  let devices: [String]

  init(main: Bool = true, linked: [String] = []) {
    self.main = main
    devices = linked
  }

  func isMain() async -> Bool { main }
  func linked() async -> [String] { devices }

  func send(to deviceId: String, _ items: [SyncItem]) async {
    state.withLock { $0[deviceId, default: []] += items }
  }

  func tokens(to deviceId: String) -> Int {
    state.withLock { $0[deviceId] ?? [] }.reduce(0) { total, item in
      guard case .linking(_, let body) = item else { return total }
      return total + (TokenItems.parse(body)?.tokens.count ?? 0)
    }
  }

  var sentNothing: Bool { state.withLock { $0.isEmpty } }
}

/// What the engine does for the other devices of the account: the main device gives by need and
/// stops when the subscription lapses, a linked device holds no credential and takes what it is given.
@Suite(.timeLimit(.minutes(1)))
struct PayEngineDevicesTests {
  static let december = Int64(1_796_860_800_000)
  static let epoch = "2026-12"

  let wallet: PayTestDatabase
  let preferences = InMemoryAutoDownloadPreferences()
  let taken = OSAllocatedUnfairLock(initialState: 0)

  init() throws {
    wallet = try PayTestDatabase()
  }

  private func engine(
    devices: FakeDevices, route: ScriptedRoute = ScriptedRoute([]),
    sender: ScriptedFundSender = ScriptedFundSender([]), chats: [PayActiveChat] = []
  ) -> PayEngine {
    let now = Self.december
    let issuer = PayIssuer(
      store: wallet.store,
      keys: FixedKeys(document: payKeysDocument(epochs: [Self.epoch, "2027-01"])),
      blinding: FakeBlinding(), transport: PayIssueTransport(routes: { [route] }),
      sources: [FixedCredentials(PayCredential(kind: "code", value: "CODE-1"))],
      preferences: preferences, nowMillis: { now })
    let funder = PayFunder(
      store: wallet.store, client: sender,
      currentEpoch: { PayEpoch(unixMillis: now) })
    return PayEngine(
      store: wallet.store, issuer: issuer,
      session: {
        MediatorSession(
          nonce: "n", features: [.pay],
          pay: .init(enforce: true, epoch: Self.epoch, nextFrom: "2026-12-25"))
      },
      lapse: PayLapse(preferences: preferences), funder: funder, preferences: preferences,
      nowMillis: { now }, sleep: { _ in }, jitter: { _ in 0 }, devices: devices,
      tokensTaken: { [taken] in taken.withLock { $0 += 1 } }, chats: { _ in chats })
  }

  private func fill(_ count: Int) async throws {
    try await wallet.store.completeIssue(
      epoch: Self.epoch, tokens: (0..<count).map { Data([UInt8($0 >> 8), UInt8($0 & 0xFF), 7]) })
  }

  @Test("the main device gives a linked device the tokens it needs and keeps the rest")
  func givesByNeed() async throws {
    try await fill(200)
    let devices = FakeDevices(linked: ["phone"])

    await engine(devices: devices).giveToDevices()

    #expect(devices.tokens(to: "phone") == TokenShares.minNeed)
    #expect(try await wallet.store.freshCount(epoch: Self.epoch) == 200 - TokenShares.minNeed)
    #expect(try await wallet.store.epochsWithBatch().contains(Self.epoch))
  }

  @Test("a short batch is shared by need, whatever its size", arguments: [1024, 4096])
  func shortBatchIsShared(pool: Int) {
    let targets = TokenShares.targets(
      pool: pool, mainNeed: 3000, needs: ["a": 3000, "b": 3000])

    #expect(targets["a"] == pool / 3)
    #expect(targets["b"] == pool / 3)
  }

  @Test("a second pass gives only what the device is still owed")
  func topsUp() async throws {
    try await fill(200)
    let devices = FakeDevices(linked: ["phone"])
    let engine = engine(devices: devices)

    await engine.giveToDevices()
    await engine.giveToDevices()

    #expect(devices.tokens(to: "phone") == TokenShares.minNeed)
  }

  @Test("a lapsed subscription gives linked devices nothing")
  func lapsedGivesNothing() async throws {
    try await fill(200)
    PayLapse(preferences: preferences).set(true)
    let devices = FakeDevices(linked: ["phone"])

    await engine(devices: devices).giveToDevices()

    #expect(devices.sentNothing)
    #expect(try await wallet.store.freshCount(epoch: Self.epoch) == 200)
  }

  @Test("a linked device asks the issuer for nothing and gives nothing")
  func linkedDeviceHoldsNoCredential() async throws {
    try await fill(10)
    let route = ScriptedRoute([])
    let devices = FakeDevices(main: false, linked: ["phone"])

    await engine(devices: devices, route: route).sessionOpened(immediate: true)

    #expect(route.requests.isEmpty)
    #expect(devices.sentNothing)
  }

  @Test("a code typed on a linked device is stored and sent nowhere")
  func linkedDeviceRefusesCodes() async throws {
    let route = ScriptedRoute([])
    let engine = engine(devices: FakeDevices(main: false), route: route)

    #expect(await engine.redeem(code: "FAM-1", kind: .family) == .refused)

    #expect(try await wallet.store.codes().isEmpty)
    #expect(route.requests.isEmpty)
  }

  @Test("a linked device keeps the tokens it is given and wakes the chats that wait for one")
  func linkedDeviceTakes() async throws {
    let engine = engine(devices: FakeDevices(main: false))
    var changes = engine.changed.stream().makeAsyncIterator()

    try await engine.take(
      GivenTokens(epoch: Self.epoch, tokens: [Data([1]), Data([2]), Data([3])]))
    #expect(await changes.next() != nil)

    #expect(try await wallet.store.freshCount(epoch: Self.epoch) == 3)
    #expect(taken.withLock { $0 } == 1)
  }

  @Test("tokens given twice, or for a month that is not wanted, are not kept")
  func repeatsAndOldMonthsAreNotKept() async throws {
    let engine = engine(devices: FakeDevices(main: false))
    let given = GivenTokens(epoch: Self.epoch, tokens: [Data([1]), Data([2])])

    try await engine.take(given)
    try await engine.take(given)
    try await engine.take(GivenTokens(epoch: "2025-01", tokens: [Data([3])]))

    #expect(try await wallet.store.freshCount(epoch: Self.epoch) == 2)
    #expect(try await wallet.store.freshCount(epoch: "2025-01") == 0)
  }

  @Test(
    "a spent token, and one that ended with its mailbox, are not taken back from a repeated item")
  func endedTokensStayEnded() async throws {
    let engine = engine(devices: FakeDevices(main: false))
    let given = GivenTokens(epoch: Self.epoch, tokens: [Data([1]), Data([2]), Data([3])])
    let peer = PayMark(did: "peer", kind: .in)
    try await engine.take(given)
    let spent = try await wallet.store.reserve(marks: [peer], epoch: Self.epoch, on: .main)
    try await wallet.store.markSpent(ids: spent.map(\.token.id))
    let shown = try await wallet.store.reserve(
      marks: [peer], epoch: Self.epoch, on: .mailbox("mailbox"))
    try await wallet.store.keep(ids: shown.map(\.token.id), for: .mailbox("mailbox"))
    try await wallet.store.forgetFunded(did: "mailbox")

    try await engine.take(given)

    #expect(try await wallet.store.freeCount(epoch: Self.epoch) == 1)
    #expect(try await wallet.store.tokenCount(epoch: Self.epoch) == 3)
  }

  @Test("the main device does not take tokens")
  func mainDoesNotTake() async throws {
    try await engine(devices: FakeDevices()).take(
      GivenTokens(epoch: Self.epoch, tokens: [Data([1])]))

    #expect(try await wallet.store.freshCount(epoch: Self.epoch) == 0)
    #expect(taken.withLock { $0 } == 0)
  }

  @Test("a linked device marks the DID its chats write to when it is given tokens")
  func linkedDeviceMarksItsOwnDid() async throws {
    let sender = ScriptedFundSender([.answers([.ok])])
    let engine = engine(
      devices: FakeDevices(main: false), sender: sender,
      chats: [PayActiveChat(own: "device", peers: [])])

    try await engine.take(GivenTokens(epoch: Self.epoch, tokens: (0..<64).map { Data([$0]) }))
    await waitUntil { sender.sent.count == 1 }

    #expect(sender.sent.map { $0.map(\.did) } == [["device"]])
  }

  @Test("tokens that cannot be stored fail, so the frame that brought them is not acknowledged")
  func tokensThatCannotBeStored() async throws {
    let engine = engine(devices: FakeDevices(main: false))
    try wallet.database.close()

    await #expect(throws: NyxDatabaseError.closed) {
      try await engine.take(GivenTokens(epoch: Self.epoch, tokens: [Data([1])]))
    }
    #expect(taken.withLock { $0 } == 0)
  }
}
