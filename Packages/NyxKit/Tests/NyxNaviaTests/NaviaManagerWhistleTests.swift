import Foundation
@preconcurrency import Navia
import NyxDomain
import NyxFoundation
import NyxProtocol
import NyxTestSupport
import Testing

@testable import NyxNavia

/// The whistle registry and the typed wall of the main socket (`F2F3-anonymous-whistles-tor`
/// the whistles protocol): nyx-android's `NaviaManagerTest` cases for
/// `WhistleDidOnMainSocketException` and `WhistlePacked`, over the fake Navia.
@MainActor
@Suite(.timeLimit(.minutes(1)))
struct NaviaManagerWhistleTests {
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

  /// An open manager holding one whistle account, `NaviaFixture.generatedDID`.
  private func managerWithWhistle() async throws -> NaviaManager {
    let manager = manager()
    _ = try await manager.generateWhistleDid(uri: "https://mediator.example/didcomm")
    navia.clearCalls()
    return manager
  }

  private let whistle = NaviaFixture.generatedDID

  @Test("the mailbox verdict is nil where the registry cannot be read, and a closed Navia throws")
  func mailboxVerdict() async throws {
    let closed = manager()
    await #expect(throws: NaviaClosedError.self) {
      try await closed.mailboxVerdictIfOpen("did:peer:other")
    }
    let manager = try await managerWithWhistle()
    #expect(try await manager.mailboxVerdictIfOpen("did:peer:other") == false)

    navia.failRegistryReads()

    #expect(try await manager.mailboxVerdictIfOpen("did:peer:third") == nil)
  }

  @Test("a whistle DID is recorded in the registry before it is returned, as not established")
  func registersTheDid() async throws {
    let manager = manager()

    let did = try await manager.generateWhistleDid(uri: "https://mediator.example/didcomm")

    #expect(did == whistle)
    let record = navia.registry[NaviaManager.whistleAccountKey(did)]
    let json = try JSONObject(parsing: #require(record))
    #expect(json.optString("did") == did)
    #expect(!json.optBoolean("established", fallback: true))
    #expect(try await manager.isWhistleDid(did))
  }

  @Test("the registry key is the lowercase hex SHA-256 of the DID, never the DID")
  func registryKeyIsHashed() {
    let key = NaviaManager.whistleAccountKey("a")
    #expect(key == "ca978112ca1bbdcafac231b39a23dc4da786eff8147c4e72b9807785afee48bb")
    #expect(!navia.registry.keys.contains(NaviaFixture.generatedDID))
  }

  @Test("a DID that was not made as a whistle DID is no whistle, and the verdict is kept")
  func unknownDidIsNoWhistle() async throws {
    let manager = manager()

    #expect(try await manager.isWhistleDid(NaviaFixture.ownDID) == false)
    #expect(try await manager.isWhistleDid(NaviaFixture.ownDID) == false)

    #expect(navia.registryReads == 1, "the second answer comes from the verdict cache")
  }

  @Test("an unreadable registry refuses a main-socket pack and never reads as not a whistle")
  func unreadableRegistryRefuses() async throws {
    let manager = manager()
    try await manager.initialize()
    navia.failRegistryReads()

    await #expect(throws: DidCommError.self) {
      _ = try await manager.packRouted(
        NaviaFixture.plaintext, from: NaviaFixture.ownDID, to: NaviaFixture.peerDID)
    }

    #expect(navia.packedMessages.isEmpty)
  }

  @Test("the five main-socket packs refuse a whistle DID before the ratchet seals anything")
  func mainSocketRefusesAWhistleDid() async throws {
    let manager = try await managerWithWhistle()
    let message = NaviaFixture.plaintext

    await #expect(throws: WhistleDidOnMainSocketError.self) {
      _ = try await manager.packRouted(message, from: whistle, to: NaviaFixture.peerDID)
    }
    await #expect(throws: WhistleDidOnMainSocketError.self) {
      _ = try await manager.packRoutedIfOpen(message, from: whistle, to: NaviaFixture.peerDID)
    }
    await #expect(throws: WhistleDidOnMainSocketError.self) {
      _ = try await manager.packDirect(message, from: whistle, to: NaviaFixture.mediatorDID)
    }
    await #expect(throws: WhistleDidOnMainSocketError.self) {
      _ = try await manager.packDirectIfOpen(message, from: whistle, to: NaviaFixture.mediatorDID)
    }
    let probe = #"{"id":"p","type":"\#(RatchetWire.typeSelfProbe)","body":"{}"}"#
    await #expect(throws: WhistleDidOnMainSocketError.self) {
      _ = try await manager.packSelfProbeIfOpen(probe, did: whistle)
    }

    #expect(navia.packedMessages.isEmpty, "nothing reached Navia")
    #expect(ratchet.sealed.isEmpty, "no session was spent on a refused frame")
  }

  @Test("a mailbox's call frame has a direct pack of its own, which the main socket's refuses")
  func mailboxPeerDirectPack() async throws {
    let manager = manager()
    let mailbox = try await manager.generateMailboxDid(uri: "https://mediator.example/didcomm")
    navia.clearCalls()
    let message = NaviaFixture.plaintext

    await #expect(throws: MailboxDidOnMainSocketError.self) {
      _ = try await manager.packDirectIfOpen(message, from: mailbox, to: NaviaFixture.peerDID)
    }
    let packed = try await manager.packMailboxPeerDirectIfOpen(
      message, from: mailbox, to: NaviaFixture.peerDID)
    await #expect(throws: NotAMailboxDidError.self) {
      _ = try await manager.packMailboxPeerDirectIfOpen(
        message, from: NaviaFixture.ownDID, to: NaviaFixture.peerDID)
    }

    #expect(packed == NaviaFixture.packed)
    #expect(navia.packedMessages.count == 1)
    #expect(ratchet.sealed.isEmpty, "a direct frame is not sealed in the ratchet")
  }

  @Test("a whistle pack hands back a WhistlePacked that carries the account and the ack id")
  func whistlePackIsTyped() async throws {
    let manager = try await managerWithWhistle()

    let routed = try await manager.packWhistleRoutedIfOpen(
      NaviaFixture.plaintext, from: whistle, to: NaviaFixture.peerDID)
    let direct = try await manager.packWhistleDirectIfOpen(
      NaviaFixture.plaintext, from: whistle, to: NaviaFixture.mediatorDID,
      createdTime: 1_700_000_000)

    #expect(routed.whistleDid == whistle)
    #expect(routed.ackId == NaviaFixture.ackId)
    #expect(direct.ackId == nil)
    let written = await routed.write(using: { @Sendable (text: String) async -> String in text })
    #expect(written == NaviaFixture.packed)
    #expect(routed.description == "WhistlePacked(length=\(NaviaFixture.packed.utf16.count))")
    #expect(!"\(routed)".contains("protected"), "the frame text is not printed")
  }

  @Test("a whistle pack from a DID that is no whistle account is refused")
  func whistlePackNeedsAWhistleDid() async throws {
    let manager = manager()
    try await manager.initialize()

    await #expect(throws: NotAWhistleDidError.self) {
      _ = try await manager.packWhistleRouted(
        NaviaFixture.plaintext, from: NaviaFixture.ownDID, to: NaviaFixture.peerDID)
    }
    await #expect(throws: NotAWhistleDidError.self) {
      _ = try await manager.packWhistleDirect(
        NaviaFixture.plaintext, from: NaviaFixture.ownDID, to: NaviaFixture.mediatorDID,
        createdTime: 1_700_000_000)
    }
  }

  @Test("a whistle routed pack seals in the ratchet like any peer frame, a direct one does not")
  func whistleRoutedPackIsSealed() async throws {
    let manager = try await managerWithWhistle()

    _ = try await manager.packWhistleRouted(
      NaviaFixture.plaintext, from: whistle, to: NaviaFixture.peerDID)
    _ = try await manager.packWhistleDirect(
      NaviaFixture.plaintext, from: whistle, to: NaviaFixture.mediatorDID,
      createdTime: 1_700_000_000)

    #expect(ratchet.sealed.count == 1)
    #expect(navia.packedMessages.count == 2)
    #expect(navia.packedMessages.first?.msgType == RatchetWire.typeMsg)
  }

  @Test("the established flag is written and read back, and a closed Navia throws")
  func establishedFlag() async throws {
    let manager = try await managerWithWhistle()

    #expect(try await manager.whistleEstablished(whistle) == false)
    try await manager.setWhistleEstablished(whistle, established: true)
    #expect(try await manager.whistleEstablished(whistle))
    try await manager.setWhistleEstablished(whistle, established: false)
    #expect(try await manager.whistleEstablished(whistle) == false)

    await manager.close()
    await #expect(throws: NaviaClosedError.self) {
      _ = try await manager.whistleEstablished(whistle)
    }
  }
}
