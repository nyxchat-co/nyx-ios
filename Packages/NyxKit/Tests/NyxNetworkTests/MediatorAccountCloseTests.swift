import Foundation
import NyxDomain
import NyxFixtures
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxNetwork

/// The `account-close` frame the app writes is the one the mediator's shared fixtures show
/// (`account_close_fixture.json`, `account_close_last_fixture.json`: navia-server's
/// `tests/fixtures/account`).
@Suite(.timeLimit(.minutes(1)))
struct MediatorAccountCloseTests {
  static let connectionID = 4
  static let socketDID = "did:peer:2.Ez6LSsocket"
  static let mediatorDID = "did:peer:2.Ez6LSmediator"
  static let session = "session-nonce-from-the-AUTH-ACK"

  let packer = FakeFramePacker()
  let writer = FakeConnectionWriter()
  let dids = FakeMediatorDidRepository()
  let correlator = ControlCorrelator()
  let clock = TestClock()
  let channel: MediatorAccountClose

  init() {
    let client = MediatorControlClient(
      correlator: correlator, writer: { [writer] in writer }, packer: packer,
      mediatorDidRepository: dids, lockDeadlineCheck: FakeLockDeadlineCheck(),
      mediatorDID: Self.mediatorDID, clock: clock)
    channel = MediatorAccountClose(
      controlClient: client, socket: FakeWebSocketRepository(), expect: { _ in },
      stopAdvertising: { _ in }, clock: clock)
  }

  private func fixture(_ name: String) throws -> JSONObject {
    try JSONObject(parsing: String(decoding: Fixtures.data(name), as: UTF8.self))
  }

  /// The plaintext `sendPage` hands to Navia for `dids` and `last`.
  private func written(_ dids: [String], last: Bool) async throws -> JSONObject {
    correlator.onAuthenticated(
      connectionID: Self.connectionID, session: MediatorSession(nonce: Self.session, features: []))
    self.dids.did = Self.socketDID
    let waiting = clock.sleeperCount
    let sent = Task { [channel] in await channel.sendPage(dids, last: last) }
    try #require(await clock.waitForSleepers(waiting + 1))
    correlator.onAck(connectionID: Self.connectionID, ids: [packer.lastID])
    #expect(await sent.value)
    return try #require(packer.plaintexts.last)
  }

  private func expectSameFrame(_ expected: JSONObject, _ actual: JSONObject) {
    #expect(actual.optString("type") == expected.optString("type"))
    #expect(actual.optString("from") == expected.optString("from"))
    #expect(actual.optJSONArray("to") == expected.optJSONArray("to"))
    let body = actual.optJSONObject("body")
    let want = expected.optJSONObject("body")
    #expect(body?.keys.sorted() == want?.keys.sorted())
    #expect(body?.optString("session") == want?.optString("session"))
    #expect(body?.optBoolean("last") == want?.optBoolean("last"))
    #expect(body?.optJSONArray("dids") == want?.optJSONArray("dids"))
  }

  @Test("a page frame equals the server fixture")
  func pageFrameEqualsTheFixture() async throws {
    let expected = try fixture("account_close_fixture.json")
    let list = try #require(expected.optJSONObject("body")?.optJSONArray("dids"))
    let listed = (0..<list.count).map { list.optString($0) }

    expectSameFrame(expected, try await written(listed, last: false))
  }

  @Test("the last page frame equals the server fixture")
  func lastPageFrameEqualsTheFixture() async throws {
    expectSameFrame(
      try fixture("account_close_last_fixture.json"), try await written([], last: true))
  }
}
