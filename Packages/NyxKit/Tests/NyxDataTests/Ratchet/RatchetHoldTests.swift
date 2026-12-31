import Foundation
import NyxDomain
import NyxFoundation
import NyxLogicTestSupport
import NyxNavia
import NyxProtocol
import Testing
import os

@testable import NyxData
@testable import NyxPersistence

/// The hold of a pair whose session a message out of a group call's room made: what such a seat is
/// owed waits until after the call, so it does not leave as the seat appears.
@Suite(.timeLimit(.minutes(2)))
struct RatchetHoldTests {
  private let clock = ManualClock(wallMillis: 1_800_000_000_000)
  /// The waits of the releases, each of which lasts until the test ends it.
  private let waits = OSAllocatedUnfairLock(
    initialState: [(wait: Duration, end: AsyncStream<Void>.Continuation)]())
  private let isSlow = OSAllocatedUnfairLock(initialState: false)

  /// Bob has taken Alice's first key out of the room; `told` is every session he has told of since.
  private func held(
    verifier: FakeDeviceVerifier? = nil,
    beforeItIsOpened: (_ bob: RatchetPeer, _ alice: RatchetPeer, _ otk: Data) async throws -> Void =
      { _, _, _ in }
  ) async throws -> (
    alice: RatchetPeer, bob: RatchetPeer, told: OSAllocatedUnfairLock<[SessionReady]>,
    owed: [String]
  ) {
    let alice = try RatchetPeer(did: "did:peer:2.EzAlice", clock: clock, seed: 1)
    let bob = try RatchetPeer(
      did: "did:peer:2.EzBob", clock: clock, seed: 2, verifier: verifier,
      holdSleep: { [waits, isSlow] wait in
        guard isSlow.withLock({ $0 }) else {
          waits.withLock { $0.append((wait, AsyncStream<Void>.makeStream().continuation)) }
          return
        }
        let (ended, end) = AsyncStream.makeStream(of: Void.self)
        waits.withLock { $0.append((wait, end)) }
        for await _ in ended {}
      })
    let bobBundle = try await bob.service.mintBundle(ourDid: bob.did)
    let aliceBundle = try await alice.service.mintBundle(ourDid: alice.did)
    _ = try await bob.service.startOutbound(
      ourDid: bob.did, peerDid: alice.did, bundle: aliceBundle)
    _ = try await alice.service.startOutbound(
      ourDid: alice.did, peerDid: bob.did, bundle: bobBundle)
    let ct = try await alice.seal("m-1", to: bob)

    let told = OSAllocatedUnfairLock(initialState: [SessionReady]())
    let ready = bob.service.sessionReady
    Task {
      for await next in ready { told.withLock { $0.append(next) } }
    }
    let owed = OSAllocatedUnfairLock(initialState: [String]())
    try await beforeItIsOpened(bob, alice, bobBundle.otk)
    let plain = await bob.service.openLive(
      ourDid: bob.did, peerDid: alice.did, ciphertext: ct, accept: { _ in true },
      held: { peer in owed.withLock { $0.append(peer) } })
    #expect(plain != nil)
    return (alice, bob, told, owed.withLock { $0 })
  }

  @Test("a spare spent by a message out of the room is owed a new one, while the pair stays held")
  func spareSpentInTheRoom() async throws {
    let used = OSAllocatedUnfairLock(initialState: [String]())
    let (alice, bob, told, _) = try await held(verifier: FakeDeviceVerifier()) { bob, alice, otk in
      try await bob.storage.deviceStore.putSpareOut(
        SpareOutRecord(
          ourDid: bob.did, peerDid: alice.did, otk: Base64Url.encode(otk), parkedAt: 1))
      bob.service.setSpareUsedHandler { ours, root in
        used.withLock { $0.append("\(ours) \(root)") }
      }
    }

    #expect(used.withLock { $0 } == ["\(bob.did) \(alice.did)"])
    #expect(isHeld(bob, alice))
    #expect(told.withLock { $0.isEmpty })
  }

  private func finishWaits() {
    for wait in waits.withLock({ $0 }) { wait.end.finish() }
  }

  private func isHeld(_ bob: RatchetPeer, _ alice: RatchetPeer) -> Bool {
    bob.service.isHeld(ourDid: bob.did, peerDid: alice.did)
  }

  private func waitUntil(_ isTrue: () -> Bool) async {
    let deadline = ContinuousClock.now + .seconds(5)
    while !isTrue(), ContinuousClock.now < deadline {
      try? await Task.sleep(for: .milliseconds(1))
    }
    #expect(isTrue())
  }

  @Test("a session made in the room is held and told of only after the call, after its own wait")
  func heldUntilAfterTheCall() async throws {
    let (alice, bob, told, owed) = try await held()

    #expect(owed == [alice.did])
    #expect(isHeld(bob, alice))
    await #expect(throws: RatchetNoSessionError.self) {
      try await bob.service.encryptUnlessHeld(
        ourDid: bob.did, peerDid: alice.did, plaintext: Data("hi".utf8))
    }
    // The keys of the call do not wait
    _ = try await bob.service.encrypt(
      ourDid: bob.did, peerDid: alice.did, plaintext: Data("key".utf8))
    #expect(told.withLock { $0.isEmpty })

    await bob.service.releaseHeld()

    #expect(!isHeld(bob, alice))
    await waitUntil { !told.withLock { $0.isEmpty } }
    #expect(
      told.withLock { $0 } == [SessionReady(ourDid: bob.did, peerDid: alice.did, wasHeld: true)])
    let wait = try #require(waits.withLock { $0.first?.wait })
    #expect(wait >= .seconds(30) && wait <= .seconds(300))
  }

  @Test("a frame of the pair releases it once no call is on, and not while one is")
  func releasedByAFrame() async throws {
    isSlow.withLock { $0 = true }
    let (alice, bob, told, _) = try await held()

    _ = try await bob.receive(try await alice.seal("m-2", to: bob), from: alice)
    #expect(isHeld(bob, alice))

    let release = Task { await bob.service.releaseHeld() }
    await waitUntil { !waits.withLock { $0.isEmpty } }
    #expect(isHeld(bob, alice))
    _ = try await bob.receive(try await alice.seal("m-3", to: bob), from: alice)

    #expect(!isHeld(bob, alice))
    await waitUntil { !told.withLock { $0.isEmpty } }
    #expect(told.withLock { $0.map(\.wasHeld) } == [true])
    finishWaits()
    await release.value
    #expect(told.withLock { $0.count } == 1)
  }

  @Test("the next call keeps a held pair past the wait of the release before it")
  func keptForTheNextCall() async throws {
    isSlow.withLock { $0 = true }
    let (alice, bob, told, _) = try await held()
    let release = Task { await bob.service.releaseHeld() }
    await waitUntil { !waits.withLock { $0.isEmpty } }

    bob.service.keepHeld()
    finishWaits()
    await release.value

    #expect(isHeld(bob, alice))
    #expect(told.withLock { $0.isEmpty })
  }

  @Test("a forgotten peer is held no longer")
  func forgotten() async throws {
    let (alice, bob, _, _) = try await held()

    try await bob.service.forgetPeer(ourDid: bob.did, peerDid: alice.did)

    #expect(!isHeld(bob, alice))
  }
}
