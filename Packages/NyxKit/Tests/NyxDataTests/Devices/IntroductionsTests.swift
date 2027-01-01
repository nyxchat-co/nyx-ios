import Foundation
import NyxDomain
import NyxFoundation
import NyxNetwork
import NyxPersistence
import NyxProtocol
import NyxTestSupport
import Testing
import os

@testable import NyxData
@testable import NyxPersistence

@Suite(.timeLimit(.minutes(1)))
struct IntroductionsTests {
  private static let root = "did:peer:2.EzAlice"
  private static let phoneDid = "did:peer:2.EzAlicePhone"
  private static let bobDid = "did:peer:2.EzBob"
  private static let chat = "chat-1"

  private let clock = ManualClock(wallMillis: 1_800_000_000_000)

  /// The main device a linked one asks: every ask is noted, and answered by `reply`.
  private final class FakeMain: MainDeviceAsking {
    private let noted = OSAllocatedUnfairLock(initialState: [String]())
    private let reply: @Sendable () async -> RootRequests.Reply

    init(_ reply: @escaping @Sendable () async -> RootRequests.Reply) { self.reply = reply }

    var asks: [String] { noted.withLock { $0 } }

    func ask(_ op: String, args: JSONObject, timeout: Duration) async -> RootRequests.Reply {
      await askOnce(op, args: args, timeout: timeout)
    }

    func askOnce(_ op: String, args: JSONObject, timeout: Duration) async -> RootRequests.Reply {
      noted.withLock { $0.append("\(op) \(args.serialized() ?? "")") }
      return await reply()
    }
  }

  /// A linked device of `root`, and the gate of its first messages to `bob`.
  private struct Rig {
    let device: RatchetPeer
    let main: FakeMain
    let introductions: Introductions
    let sealer: RatchetSealer

    func isKnown() async throws -> Bool {
      try await introductions.isKnown(
        ourDid: IntroductionsTests.phoneDid, peerDid: IntroductionsTests.bobDid)
    }

    func seal(to bob: String) async throws -> RatchetOutbound {
      try await sealer.seal(
        RatchetOutbound(id: "m-1", type: RatchetPeer.chatType, body: "a"), from: device.did, to: bob
      )
    }
  }

  private func rig(
    linked: Bool = true, maximum: Bool = false, heard: Bool = false,
    reply: @escaping @Sendable () async -> RootRequests.Reply
  ) async throws -> Rig {
    let device = try RatchetPeer(did: Self.phoneDid, clock: clock, seed: 4)
    if linked {
      try await device.storage.deviceStore.putOwnDevice(
        OwnDeviceRecord(
          id: "main", name: "phone", platform: "android", main: true, linkOurDid: "l-ours",
          linkPeerDid: "l-peer"))
    }
    _ = try await device.storage.deviceStore.apply(
      DeviceListRecord(
        rootDid: Self.root, own: true, version: 5, tag: "tag5", blob: Data([9, 8, 7])),
      devices: [
        DeviceRecord(
          rootDid: Self.root, deviceDid: Self.phoneDid, ik: Data(count: 32), thisDevice: true)
      ], now: 1)
    let main = FakeMain(reply)
    let introductions = Introductions(
      directory: device.storage.devices, requests: { main }, atMaximum: { maximum },
      heard: { _, _ in heard }, chatOf: { _, _ in Self.chat },
      askSession: { ours, peer in
        await device.service.requestReset(ourDid: ours, peerDid: peer, reason: .new)
      })
    let sealer = RatchetSealer(
      service: { device.service }, devices: { device.storage.devices },
      firstWriteHeld: { _ in false },
      mayOpen: { await introductions.mayOpen(ourDid: $0, peerDid: $1) }, clock: clock)
    return Rig(device: device, main: main, introductions: introductions, sealer: sealer)
  }

  struct Row: Sendable, CustomTestStringConvertible {
    let testDescription: String
    var reply: RootRequests.Reply = .done(JSONObject())
    var linked = true
    var maximum = false
    var heard = false
    var knownBefore = false
    var knownAfter = true
    var asks = 1
  }

  static let rows: [Row] = [
    Row(testDescription: "announced"),
    Row(testDescription: "a main device without the ask", reply: .failed("unsupported")),
    Row(
      testDescription: "a list that cannot leave yet", reply: .failed("later"), knownAfter: false),
    Row(testDescription: "no answer", reply: .timedOut, knownAfter: false, asks: 10),
    Row(testDescription: "no main device", reply: .noMainDevice, knownAfter: false),
    Row(testDescription: "heard from", heard: true, knownBefore: true, asks: 0),
    Row(testDescription: "on the main device", linked: false, knownBefore: true, asks: 0),
    Row(testDescription: "at Maximum", maximum: true, knownBefore: true, asks: 0),
  ]

  @Test(
    "a contact knows this device once heard from or announced, and only then",
    arguments: rows)
  func known(row: Row) async throws {
    let reply = row.reply
    let rig = try await rig(
      linked: row.linked, maximum: row.maximum, heard: row.heard, reply: { reply })

    #expect(try await rig.isKnown() == row.knownBefore)
    if !row.knownBefore {
      #expect(
        await rig.introductions.ensure(Self.chat, wait: .seconds(30)) == row.knownAfter)
    }

    #expect(try await rig.isKnown() == row.knownAfter)
    #expect(rig.main.asks.count == row.asks)
    #expect(rig.main.asks.allSatisfy { $0 == "announce {\"conv\":\"chat-1\"}" })
  }

  @Test("the lock drops what was announced, and an ask under way then records nothing")
  func lockForgets() async throws {
    let answered = AsyncOneShot<RootRequests.Reply>()
    let rig = try await rig(reply: { (try? await answered.value()) ?? .timedOut })

    let waiting = Task { await rig.introductions.ensure(Self.chat, wait: .seconds(30)) }
    #expect(await waitUntil { !rig.main.asks.isEmpty })
    await rig.introductions.onLocked()
    #expect(await waiting.value == false)
    answered.complete(.done(JSONObject()))

    #expect(await rig.introductions.ensure(Self.chat, wait: .seconds(30)))
    #expect(rig.main.asks.count == 2, "what the first answer said was not kept")
    await rig.introductions.onLocked()
    #expect(try await !rig.isKnown())
  }

  @Test(
    "no init leaves for a contact before the main device announced the chat, and one does after")
  func initWaitsForTheAnnouncement() async throws {
    let answered = AsyncOneShot<RootRequests.Reply>()
    let rig = try await rig(reply: { (try? await answered.value()) ?? .timedOut })

    for _ in 0..<2 {
      await #expect(throws: RatchetNoSessionError.self) { _ = try await rig.seal(to: Self.bobDid) }
    }
    #expect(await waitUntil { !rig.main.asks.isEmpty })
    #expect(rig.device.initSender.all.isEmpty)

    answered.complete(.done(JSONObject()))

    #expect(await waitUntil { !rig.device.initSender.all.isEmpty })
    #expect(rig.device.initSender.all.map(\.peerDid) == [Self.bobDid])
    #expect(rig.main.asks.count == 1, "one ask for the chat, whoever waits")
  }

  @Test("a spare starts the session with the list in band, and the main device is asked nothing")
  func spareAsksNothing() async throws {
    let rig = try await rig(reply: { .timedOut })
    let bob = try RatchetPeer(did: Self.bobDid, clock: clock, seed: 2)
    let bundle = try await bob.service.mintBundle(ourDid: bob.did)
    try await rig.device.storage.ratchet.putPeer(
      RatchetPeerRecord(
        ourDid: Self.phoneDid, peerDid: bob.did, peerIk: bundle.ik, lastInitTime: 0, initSentAt: 0))
    try await rig.device.storage.deviceStore.putSpareIn(
      SpareInRecord(
        peerDid: bob.did, ourDid: Self.phoneDid, otk: Base64Url.encode(bundle.otk),
        kem: Base64Url.encode(bundle.kem), caps: Int64(bundle.caps), receivedAt: 1))

    let outer = try await rig.seal(to: bob.did)

    #expect(RatchetWire.devices(ofOuterBody: outer.body) == Data([9, 8, 7]))
    #expect(rig.main.asks.isEmpty)
    #expect(rig.device.initSender.all.isEmpty)
  }
}
