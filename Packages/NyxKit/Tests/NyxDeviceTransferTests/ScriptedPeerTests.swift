import Foundation
import NyxDomain
import NyxFixtures
import NyxFoundation
import NyxTestSupport
import NyxTransferProtocol
import Testing
import os

@testable import NyxDeviceTransfer

/// The session of `transfer_fixture.json`'s `wire`: every byte each side writes between fixed keys,
/// which nyx-android's own code produced (`scripts/fixtures/transfer/generate.sh`).
private struct Wire: Decodable {
  let now: Int64
  let qr: String
  let addrs: [String]
  let oldPrivate: String
  let newPrivate: String
  let sid: String
  let psk: String
  let sas: String
  let archiveKey: String
  let newToOld: String
  let confirmFrame: String
  let archive: String
  let ackFrame: String
  let wrongAckFrame: String

  private struct Root: Decodable {
    let wire: Wire
  }

  static func load() throws -> Wire {
    try JSONDecoder().decode(Root.self, from: Fixtures.data("transfer_fixture.json")).wire
  }

  var endpoints: [TransferEndpoint] {
    addrs.map { text in
      let halves = text.split(separator: ":")
      guard halves.count == 2, let address = TransferAddress(halves[0]),
        let port = UInt16(halves[1])
      else { preconditionFailure("not an endpoint: \(text)") }
      return TransferEndpoint(address: address, port: port)
    }
  }

  var rig: LoopbackRig { LoopbackRig(wall: Date(timeIntervalSince1970: Double(now) / 1_000)) }
}

/// The real server and the real client against a scripted peer that writes and expects the bytes of
/// the Kotlin session, over sockets that do not share a line of code with the transfer.
@Suite(.timeLimit(.minutes(2)))
struct ScriptedPeerTests {
  /// The endpoints the server listens on, kept for the peer to dial: the QR advertises the ones of
  /// the recorded session instead.
  private final class Listening: Sendable {
    private let endpoints = OSAllocatedUnfairLock(initialState: [TransferEndpoint]())

    func set(_ endpoints: [TransferEndpoint]) { self.endpoints.withLock { $0 = endpoints } }

    var port: UInt16 { endpoints.withLock { $0.first?.port ?? 0 } }
  }

  /// A server that replays the old phone of `wire`.
  private func replayServer(_ wire: Wire, rig: LoopbackRig, listening: Listening) throws
    -> TransferServer
  {
    let advertised = wire.endpoints
    return rig.server(
      advertised: { real in
        listening.set(real)
        return advertised
      },
      pairingInputs: PairingInputs(
        keys: try PairingCrypto.KeyPair(privateKey: Hex.bytes(wire.oldPrivate)),
        sid: Hex.bytes(wire.sid), psk: Hex.bytes(wire.psk)))
  }

  // MARK: - The peer is the new phone

  @Test("should write the QR, the confirmation and the end of the stream as the Kotlin server did")
  func serverAgainstScriptedNewPhone() async throws {
    let wire = try Wire.load()
    let rig = wire.rig
    let listening = Listening()
    let server = try replayServer(wire, rig: rig, listening: listening)
    let qr = try await server.open()
    #expect(qr == wire.qr)

    let peer = try RawPeer(port: listening.port)
    peer.send(Hex.bytes(wire.newToOld))
    #expect(pairedSas(try await waitFor(server, isPaired)) == wire.sas)
    #expect(server.confirmSas(wire.sas))
    #expect(peer.read(exactly: Hex.bytes(wire.confirmFrame).count) == Hex.bytes(wire.confirmFrame))

    let link = try await server.awaitChannel()
    #expect(link.key.array == Hex.bytes(wire.archiveKey))
    let archive = Data(Hex.bytes(wire.archive))
    let sink = link.stream
    try await onThread {
      try write(archive, to: sink, chunk: 1_000)
      try sink.close()
    }
    #expect(peer.readToEnd() == Array(archive))  // the stream ends with a FIN, and only then
    #expect(try await waitFor(server, \.isTerminal) == .done)

    // The FIN was a half-close: the peer's acknowledgement still crosses
    peer.send(Hex.bytes(wire.ackFrame))
    #expect(await server.awaitImported(timeout: .seconds(5)))
  }

  @Test("should not count a wrong acknowledgement as imported")
  func serverRefusesAWrongAck() async throws {
    let wire = try Wire.load()
    let rig = wire.rig
    let listening = Listening()
    let server = try replayServer(wire, rig: rig, listening: listening)
    _ = try await server.open()
    let peer = try RawPeer(port: listening.port)
    peer.send(Hex.bytes(wire.newToOld))
    _ = try await waitFor(server, isPaired)
    #expect(server.confirmSas(wire.sas))
    _ = peer.read(exactly: Hex.bytes(wire.confirmFrame).count)
    let sink = try await server.awaitChannel().stream
    try await onThread { try sink.close() }

    peer.send(Hex.bytes(wire.wrongAckFrame))

    #expect(await server.awaitImported(timeout: .seconds(5)) == false)
  }

  @Test("should keep an acknowledgement that arrives while the SAS-wait receive is pending")
  func ackFrameSurvivesTheSasWaitReceive() async throws {
    // The watcher of the SAS wait armed a receive, and stopped when the user confirmed; that receive
    // is still pending when this peer, which reads the confirmation and answers at once, sends the
    // acknowledgement. The bytes it takes must reach the read of the acknowledgement.
    let wire = try Wire.load()
    let rig = wire.rig
    let listening = Listening()
    let server = try replayServer(wire, rig: rig, listening: listening)
    _ = try await server.open()
    let peer = try RawPeer(port: listening.port)
    peer.send(Hex.bytes(wire.newToOld))
    _ = try await waitFor(server, isPaired)
    #expect(server.confirmSas(wire.sas))
    _ = peer.read(exactly: Hex.bytes(wire.confirmFrame).count)
    peer.send(Hex.bytes(wire.ackFrame))
    let sink = try await server.awaitChannel().stream
    try await onThread { try sink.close() }

    #expect(await server.awaitImported(timeout: .seconds(5)))
  }

  @Test("should send archive data without a FIN until the stream is closed")
  func dataIsNotAFin() async throws {
    let wire = try Wire.load()
    let rig = wire.rig
    let listening = Listening()
    let server = try replayServer(wire, rig: rig, listening: listening)
    _ = try await server.open()
    let peer = try RawPeer(port: listening.port)
    peer.send(Hex.bytes(wire.newToOld))
    _ = try await waitFor(server, isPaired)
    #expect(server.confirmSas(wire.sas))
    _ = peer.read(exactly: Hex.bytes(wire.confirmFrame).count)
    let sink = try await server.awaitChannel().stream

    try await onThread { try write(Data(repeating: 9, count: 100), to: sink) }
    #expect(peer.read(exactly: 100) == [UInt8](repeating: 9, count: 100))
    #expect(peer.read(timeout: 0.5) == .timeout)  // no end of stream yet

    try await onThread { try sink.close() }
    #expect(peer.read() == .end)
    server.cancel()
  }

  // MARK: - The peer is the old phone

  @Test("should write the proof and the acknowledgement as the Kotlin client did")
  func clientAgainstScriptedOldPhone() async throws {
    let wire = try Wire.load()
    let rig = wire.rig
    let listener = try RawListener()
    let port = listener.port
    let client = rig.client(
      policy: .privateLan,
      target: { _ in TransferEndpoint(address: loopback, port: port) },
      pairingKeys: try PairingCrypto.KeyPair(privateKey: Hex.bytes(wire.newPrivate)))

    try await client.connect(qr: wire.qr)
    let peer = try #require(listener.accept())
    let expectedOpening = Hex.bytes(wire.newToOld)
    #expect(peer.read(exactly: expectedOpening.count) == expectedOpening)
    #expect(pairedSas(client.state) == wire.sas)

    peer.send(Hex.bytes(wire.confirmFrame))
    let link = try await client.awaitChannel()
    #expect(link.key.array == Hex.bytes(wire.archiveKey))
    let archive = Hex.bytes(wire.archive)
    peer.send(archive)
    peer.shutdownSending()
    let source = link.stream
    let received = try await onThread { try readAll(source) }
    #expect(Array(received) == archive)
    #expect(try await waitFor(client, \.isTerminal) == .done)

    try await client.sendImported()
    let expectedAck = Hex.bytes(wire.ackFrame)
    #expect(peer.read(exactly: expectedAck.count) == expectedAck)
  }

  @Test("should refuse a confirmation tag that is not the session's")
  func clientRefusesAWrongConfirmation() async throws {
    let wire = try Wire.load()
    let rig = wire.rig
    let listener = try RawListener()
    let port = listener.port
    let client = rig.client(
      policy: .privateLan,
      target: { _ in TransferEndpoint(address: loopback, port: port) },
      pairingKeys: try PairingCrypto.KeyPair(privateKey: Hex.bytes(wire.newPrivate)))
    try await client.connect(qr: wire.qr)
    let peer = try #require(listener.accept())

    peer.send(Hex.bytes(wire.wrongAckFrame))  // a frame of 32 bytes that is no tag of this K

    #expect(try await waitFor(client, \.isTerminal) == .failed(.authFailed))
    _ = peer
  }

  @Test("should refuse a code that is stale")
  func clientRefusesAStaleCode() async throws {
    let wire = try Wire.load()
    let later = LoopbackRig(wall: Date(timeIntervalSince1970: Double(wire.now) / 1_000 + 3_600))
    let client = later.client(policy: .privateLan)
    #expect(await failure { try await client.connect(qr: wire.qr) } == .invalidQr)
  }
}
