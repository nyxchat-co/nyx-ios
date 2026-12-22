import Foundation
import NyxDomain
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxNavia

/// The ratchet at `NaviaManager`'s pack choke point (navia's `docs/protocol.md`):
/// nyx-android's `NaviaManagerTest` cases for the sealer, over a `RatchetPacking` that records
/// what it is asked and answers what a test sets.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct NaviaManagerRatchetTests {
  private let navia = FakeNavia()
  private let keyGate = KeyGate.opened(.testKeys(naviaSeed: NaviaFixture.seed))
  private let folder = TemporaryFolder("NyxNaviaTests")
  private let ratchet = FakeRatchet()

  private func manager() -> NaviaManager {
    NaviaManager(
      keyGate: keyGate, mediatorOrigin: NaviaFixture.mediatorOrigin,
      storage: NaviaStorage(
        directory: folder.url.appending(path: "navia", directoryHint: .isDirectory)),
      ratchet: ratchet, makeInterface: navia.factory, queue: navia.queue,
      log: RecordingLogSink().log(.navia))
  }

  private func initializedManager() async throws -> NaviaManager {
    let manager = manager()
    try await manager.initialize()
    navia.clearCalls()
    return manager
  }

  @Test("packRouted and packRoutedIfOpen hand Navia the ratchet message, not the plaintext")
  func sealsBothPacks() async throws {
    let manager = try await initializedManager()

    _ = try await manager.packRouted(
      NaviaFixture.plaintext, from: NaviaFixture.ownDID, to: NaviaFixture.peerDID)
    _ = try await manager.packRoutedIfOpen(
      NaviaFixture.plaintext, from: NaviaFixture.ownDID, to: NaviaFixture.peerDID)

    let sent = navia.packedMessages
    #expect(sent.count == 2)
    for message in sent {
      #expect(message.msgType == RatchetWire.typeMsg)
      #expect(message.body == RatchetWire.outerBody(Data("sealed".utf8)))
      #expect(message.id != "m-1", "the outer id is random, not the message's")
      #expect(!message.body.contains("hi"), "the text stays inside the ciphertext")
    }
    // The inner message goes to the sealer under its own id, type and body
    let asked = ratchet.sealed
    #expect(asked.count == 2)
    #expect(asked.first?.id == "m-1")
    #expect(asked.first?.type == "https://didcomm.org/basicmessage/2.0/message")
    #expect(asked.first?.body == "hi")
    // A send that names no time of writing leaves the receiver to stamp it with the mediator's
    #expect(asked.first?.sentAt == nil)
  }

  @Test("a linked device packs from its own DID for the root a caller names")
  func packsFromTheDevicesOwnDid() async throws {
    let manager = try await initializedManager()
    ratchet.sends(from: "did:peer:2.EzLinked", forRoot: NaviaFixture.ownDID)

    _ = try await manager.packRouted(
      NaviaFixture.plaintext, from: NaviaFixture.ownDID, to: NaviaFixture.peerDID)
    _ = try await manager.packRoutedIfOpen(
      NaviaFixture.plaintext, from: NaviaFixture.ownDID, to: NaviaFixture.peerDID)

    #expect(navia.packedMessages.map(\.from) == ["did:peer:2.EzLinked", "did:peer:2.EzLinked"])
  }

  @Test("packRouted hands the sealer the time a resend names, and puts it nowhere outside it")
  func sentAtGoesToTheSealerOnly() async throws {
    let manager = try await initializedManager()
    var envelope = try JSONObject(parsing: NaviaFixture.plaintext)
    envelope.put("sent_at", 1_700_000_000_000 as Int64)
    let text = try #require(envelope.serialized())

    _ = try await manager.packRouted(text, from: NaviaFixture.ownDID, to: NaviaFixture.peerDID)
    _ = try await manager.packRoutedIfOpen(
      text, from: NaviaFixture.ownDID, to: NaviaFixture.peerDID)

    #expect(ratchet.sealed.map(\.sentAt) == [1_700_000_000_000, 1_700_000_000_000])
    for message in navia.packedMessages {
      #expect(!message.body.contains("1700000000000"), "the time stays inside the ciphertext")
    }
  }

  @Test(
    "a sent_at that is no integer is not passed on",
    arguments: [#""soon""#, "1.7e12", "true", "null"])
  func sentAtThatIsNoTimeIsDropped(value: String) async throws {
    let manager = try await initializedManager()
    let text =
      #"{"id":"m-1","type":"https://didcomm.org/basicmessage/2.0/message","body":"hi","sent_at":\#(value)}"#

    _ = try await manager.packRouted(text, from: NaviaFixture.ownDID, to: NaviaFixture.peerDID)

    #expect(ratchet.sealed.map(\.sentAt) == [nil])
  }

  @Test("a pair with no session reaches Navia not at all")
  func noSessionPacksNothing() async throws {
    let manager = try await initializedManager()
    ratchet.failWithNoSession()

    await #expect(throws: RatchetNoSessionError.self) {
      _ = try await manager.packRouted(
        NaviaFixture.plaintext, from: NaviaFixture.ownDID, to: NaviaFixture.peerDID)
    }

    #expect(navia.packedMessages.isEmpty)
  }

  @Test("a pack on a closed Navia seals nothing: the session is not spent on a frame never made")
  func closedNaviaSealsNothing() async throws {
    let manager = manager()

    await #expect(throws: NaviaClosedError.self) {
      _ = try await manager.packRoutedIfOpen(
        NaviaFixture.plaintext, from: NaviaFixture.ownDID, to: NaviaFixture.peerDID)
    }

    #expect(ratchet.sealed.isEmpty)
  }

  @Test("the self probe leaves bare, and only a trust-ping may")
  func selfProbeIsBareAndOnlyATrustPing() async throws {
    let manager = try await initializedManager()
    let ping = #"{"id":"p-1","type":"\#(RatchetWire.typeSelfProbe)","body":"{}"}"#

    _ = try await manager.packSelfProbeIfOpen(ping, did: NaviaFixture.ownDID)
    // Anything else, a chat message above all, is refused before it reaches Navia
    await #expect(throws: SelfProbeTypeError.self) {
      _ = try await manager.packSelfProbeIfOpen(NaviaFixture.plaintext, did: NaviaFixture.ownDID)
    }

    let sent = try #require(navia.packedMessages.first)
    #expect(navia.packedMessages.count == 1)
    #expect(sent.msgType == RatchetWire.typeSelfProbe)
    #expect(sent.from == NaviaFixture.ownDID && sent.to == [NaviaFixture.ownDID])
    #expect(ratchet.sealed.isEmpty, "the probe never touches the ratchet")
  }

  @Test("removing the keys of a DID takes its sessions with them")
  func removingKeysForgetsTheDid() async throws {
    let manager = try await initializedManager()

    try await manager.removeDidKeysIfOpen(NaviaFixture.ownDID)

    #expect(ratchet.forgotten == [NaviaFixture.ownDID])
  }

  @Test("a rebind of a whistle thread reaches the ratchet with the pair and the bundle")
  func rebindReachesTheRatchet() async throws {
    let manager = try await initializedManager()
    let bundle = PeerBundle(
      ik: Data(repeating: 1, count: 32), otk: Data(repeating: 2, count: 32),
      kem: Data(repeating: 3, count: 1184), caps: 0)

    try await manager.rebindRatchetPeer(
      ourDid: NaviaFixture.ownDID, oldPeerDid: NaviaFixture.peerDID, newPeerDid: "did:peer:2.EzNew",
      bundle: bundle, alongside: {})

    #expect(
      ratchet.rebinds == [
        FakeRatchet.Rebind(
          ourDid: NaviaFixture.ownDID, oldPeerDid: NaviaFixture.peerDID,
          newPeerDid: "did:peer:2.EzNew", bundle: bundle)
      ])
  }

  @Test("a rebind hands the caller's writes to the ratchet, which runs them with the move")
  func rebindRunsTheAlongsideWithTheMove() async throws {
    let manager = try await initializedManager()
    let bundle = PeerBundle(
      ik: Data(repeating: 1, count: 32), otk: Data(repeating: 2, count: 32),
      kem: Data(repeating: 3, count: 1184), caps: 0)
    let ran = OSAllocatedUnfairLock(initialState: 0)

    try await manager.rebindRatchetPeer(
      ourDid: NaviaFixture.ownDID, oldPeerDid: NaviaFixture.peerDID, newPeerDid: "did:peer:2.EzNew",
      bundle: bundle, alongside: { ran.withLock { $0 += 1 } })

    #expect(ran.withLock { $0 } == 1)
    #expect(ratchet.rebinds.count == 1)
  }

  @Test("a rebind on a manager built without the ratchet is refused, not skipped")
  func rebindWithoutTheRatchet() async throws {
    let plain = NaviaManager(
      keyGate: keyGate, mediatorOrigin: NaviaFixture.mediatorOrigin,
      storage: NaviaStorage(
        directory: folder.url.appending(path: "plain-rebind", directoryHint: .isDirectory)),
      makeInterface: navia.factory, queue: navia.queue, log: RecordingLogSink().log(.navia))
    let bundle = PeerBundle(
      ik: Data(repeating: 1, count: 32), otk: Data(repeating: 2, count: 32),
      kem: Data(repeating: 3, count: 1184), caps: 0)

    await #expect(throws: RatchetLayerMissingError.self) {
      try await plain.rebindRatchetPeer(
        ourDid: NaviaFixture.ownDID, oldPeerDid: NaviaFixture.peerDID,
        newPeerDid: "did:peer:2.EzNew", bundle: bundle, alongside: {})
    }
  }

  @Test("a manager built without the ratchet packs what it is given")
  func withoutTheRatchet() async throws {
    let plain = NaviaManager(
      keyGate: keyGate, mediatorOrigin: NaviaFixture.mediatorOrigin,
      storage: NaviaStorage(
        directory: folder.url.appending(path: "plain", directoryHint: .isDirectory)),
      makeInterface: navia.factory, queue: navia.queue, log: RecordingLogSink().log(.navia))

    _ = try await plain.packRouted(
      NaviaFixture.plaintext, from: NaviaFixture.ownDID, to: NaviaFixture.peerDID)

    #expect(navia.packedMessages.map(\.body) == ["hi"])
  }
}

/// A `RatchetPacking` that seals every message to the bytes "sealed" and records what it was
/// asked.
final class FakeRatchet: RatchetPacking {
  /// One `rebindPeer` call.
  struct Rebind: Sendable, Equatable {
    let ourDid: String
    let oldPeerDid: String
    let newPeerDid: String
    let bundle: PeerBundle
  }

  private struct State: Sendable {
    var sealed: [RatchetOutbound] = []
    var forgotten: [String] = []
    var rebinds: [Rebind] = []
    var rebindFailure: (any Error)?
    var startFailure: (any Error)?
    var noSession = false
    var senders: [String: String] = [:]
  }

  private let state = OSAllocatedUnfairLock(initialState: State())

  var sealed: [RatchetOutbound] { state.withLock { $0.sealed } }
  var forgotten: [String] { state.withLock { $0.forgotten } }
  var rebinds: [Rebind] { state.withLock { $0.rebinds } }

  func failWithNoSession() { state.withLock { $0.noSession = true } }

  /// Makes the device send from `did` for the root `root`, as a linked device does.
  func sends(from did: String, forRoot root: String) { state.withLock { $0.senders[root] = did } }

  /// Makes every later `rebindPeer` throw `error`.
  func failRebind(with error: any Error) { state.withLock { $0.rebindFailure = error } }

  /// Makes every later `startOutbound` throw `error`.
  func failStart(with error: any Error) { state.withLock { $0.startFailure = error } }

  func seal(_ message: RatchetOutbound, from: String, to: String) async throws -> RatchetOutbound {
    try state.withLock {
      if $0.noSession { throw RatchetNoSessionError() }
      $0.sealed.append(message)
    }
    return RatchetOutbound(
      id: "outer-id", type: RatchetWire.typeMsg, body: RatchetWire.outerBody(Data("sealed".utf8)))
  }

  func senderDid(forRoot did: String) async throws -> String {
    state.withLock { $0.senders[did] ?? did }
  }

  func awaits(from: String, to: String) async throws -> Bool { false }

  func forget(did: String) async throws { state.withLock { $0.forgotten.append(did) } }

  func mintBundle(did: String) async throws -> PeerBundle {
    PeerBundle(
      ik: Data(repeating: 1, count: 32), otk: Data(repeating: 2, count: 32),
      kem: Data(repeating: 3, count: 1184), caps: 0)
  }

  func startOutbound(ourDid: String, peerDid: String, bundle: PeerBundle) async throws {
    try state.withLock { if let failure = $0.startFailure { throw failure } }
  }

  func rebindPeer(
    ourDid: String, oldPeerDid: String, newPeerDid: String, bundle: PeerBundle,
    alongside: @Sendable () async throws -> Void
  ) async throws {
    try state.withLock {
      if let failure = $0.rebindFailure { throw failure }
      $0.rebinds.append(
        Rebind(ourDid: ourDid, oldPeerDid: oldPeerDid, newPeerDid: newPeerDid, bundle: bundle))
    }
    try await alongside()
  }

  func peersAdded(ourGroupDid: String, memberDids: [String]) async throws {}

  func peersRemoved(ourGroupDid: String, memberDids: [String]) async throws {}
}
