import Foundation
import NyxFoundation
import NyxNetwork
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxData

/// `MediatorInviteKeys` over the real control client: the frames wait for `prekey/1`, and every
/// call is its own frame under its own id.
@Suite(.timeLimit(.minutes(1)))
struct MediatorInviteKeysTests {
  private static let nonce = "nxOV5L-Q5IU1RQVVwZqaVg"
  private static let did = "did:peer:2.EzInviter"

  private let packer = FakeFramePacker()
  private let correlator = ControlCorrelator()
  private let clock = TestClock()
  private let keys: MediatorInviteKeys

  init() {
    keys = MediatorInviteKeys(
      controlClient: MediatorControlClient(
        correlator: correlator, writer: { FakeConnectionWriter() }, packer: packer,
        mediatorDidRepository: FakeMediatorDidRepository(did: "did:peer:2.EzSocket"),
        lockDeadlineCheck: FakeLockDeadlineCheck(), mediatorDID: "did:peer:2.EzMediator",
        clock: clock))
  }

  private func connect(features: Set<MediatorFeature>) {
    correlator.onAuthenticated(
      connectionID: 1, session: MediatorSession(nonce: Self.nonce, features: features))
  }

  @Test("a session without prekey/1 sends nothing and the key is permanently unavailable")
  func requiresThePrekeyFeature() async throws {
    connect(features: [.blob])

    let fetched = try await keys.fetch(did: Self.did)

    #expect(fetched == .failed(permanent: true))
    #expect(packer.calls.isEmpty)
    #expect(!keys.listed())
  }

  @Test("each call is a frame under a fresh id")
  func freshIdPerCall() async throws {
    connect(features: [.prekey])
    #expect(keys.listed())

    var ids: [String] = []
    for _ in 0..<2 {
      let waiting = clock.sleeperCount
      let task = Task { try await keys.fetch(did: Self.did) }
      try #require(await clock.waitForSleepers(waiting + 1))
      ids.append(packer.lastID)
      correlator.onNack(connectionID: 1, ids: [packer.lastID], code: .gone, retryAfterSeconds: nil)
      #expect(try await task.value == .failed(permanent: true))
    }

    #expect(ids.count == 2 && ids[0] != ids[1] && !ids[0].isEmpty)
  }
}
