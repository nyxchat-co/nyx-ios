import CryptoKit
import Foundation
import NyxDomain
import NyxFoundation
import NyxTestSupport
import NyxTransferProtocol
import Testing

@testable import NyxDeviceTransfer

/// The port of nyx-android's `TransferLoopbackTest`: the real server and client over 127.0.0.1,
/// with the address policy that lets loopback through, and a `TestClock` for every deadline, so a
/// test that expires a window moves the clock.
@Suite(.timeLimit(.minutes(2)))
struct TransferLoopbackTests {
  let rig = LoopbackRig()

  /// Connects `client` to `server` and waits until both are paired.
  private func pair(_ server: TransferServer, _ client: TransferClient) async throws -> String {
    try await client.connect(qr: server.open())
    let sas = try #require(pairedSas(client.state))
    _ = try await waitFor(server, isPaired)
    return sas
  }

  @Test("should stream five MiB through, and both sides share the SAS")
  func streamsFiveMibThroughAndBothSidesShareTheSas() async throws {
    let server = rig.server()
    let client = rig.client()
    try await client.connect(qr: server.open())
    let newSas = try #require(pairedSas(client.state))
    let oldSas = try #require(pairedSas(try await waitFor(server, isPaired)))
    #expect(oldSas == newSas)
    #expect(server.confirmSas(newSas))
    let out = try await server.awaitChannel()
    let inp = try await client.awaitChannel()
    #expect(out.key.array == inp.key.array)
    #expect(out.key.count == 32)

    let data = repeatableBytes(count: 5 * 1024 * 1024, seed: 7)
    let sink = out.stream
    let source = inp.stream
    async let written: Void = onThread {
      try write(data, to: sink)
      try sink.close()
    }
    async let received = onThread { try readAll(source) }
    try await written
    let got = try await received
    #expect(got.count == data.count)
    #expect(SHA256.hash(data: got) == SHA256.hash(data: data))
    #expect(try await waitFor(server, \.isTerminal) == .done)
    #expect(try await waitFor(client, \.isTerminal) == .done)
    try await client.sendImported()
    #expect(await server.awaitImported(timeout: .seconds(3)))
  }

  @Test("should open the channel with no digits typed when both ends are in link mode")
  func linkModeNeedsNoDigits() async throws {
    let server = rig.server(skipSas: true)
    let client = rig.client(skipSas: true)
    try await client.connect(qr: server.open())

    #expect(try #require(pairedSas(client.state)).isEmpty)
    let out = try await server.awaitChannel()
    let inp = try await client.awaitChannel()

    #expect(out.key.array == inp.key.array)
    #expect(!server.confirmSas(""))
    server.cancel()
  }

  @Test(
    "a dial nobody started goes only to an address on a network of this phone",
    arguments: [true, false])
  func dialStaysOnItsNetworks(onNetwork: Bool) async throws {
    let server = rig.server(skipSas: true)
    let network = LocalNetwork(
      address: onNetwork ? loopback : TransferAddress(192, 168, 1, 20),
      netmask: TransferAddress(255, 0, 0, 0))
    let client = rig.client(skipSas: true, networks: { [network] })
    let qr = try await server.open()

    if onNetwork {
      try await client.connect(qr: qr)
      #expect(isPaired(client.state))
    } else {
      #expect(await failure { try await client.connect(qr: qr) } == .unreachable)
    }
    client.cancel()
    server.cancel()
  }

  @Test("should not count the archive as imported when no acknowledgement arrives")
  func noAckMeansNotImported() async throws {
    let server = rig.server()
    let client = rig.client()
    let sas = try await pair(server, client)
    #expect(server.confirmSas(sas))
    let out = try await server.awaitChannel()
    _ = try await client.awaitChannel()
    try out.stream.close()

    async let imported = server.awaitImported(timeout: .milliseconds(300))
    try #require(await rig.clock.waitForSleepers(1))
    // the timer of the ack window is the newest sleeper: move past it
    rig.clock.advance(by: .milliseconds(300))
    #expect(await imported == false)
  }

  @Test("should ignore a confirm before the SAS exists, and after it was decided")
  func anEarlyConfirmIsIgnored() async throws {
    let server = rig.server()
    let client = rig.client()
    #expect(!server.confirmSas("000000"))  // idle
    let qr = try await server.open()
    #expect(!server.confirmSas("000000"))  // listening
    try await client.connect(qr: qr)
    let sas = try #require(pairedSas(client.state))
    _ = try await waitFor(server, isPaired)
    #expect(!server.confirmSas(wrongSas(sas)))
    #expect(server.confirmSas(sas))
    #expect(!server.confirmSas(sas))  // already decided
    server.cancel()
  }

  @Test("should end the session on the third wrong entry")
  func threeWrongEntriesEndTheSession() async throws {
    let server = rig.server()
    let client = rig.client()
    let wrong = wrongSas(try await pair(server, client))
    #expect(!server.confirmSas(wrong))
    #expect(!server.confirmSas(wrong))
    #expect(isPaired(server.state))
    #expect(!server.confirmSas(wrong))
    #expect(try await waitFor(server, \.isTerminal) == .failed(.sasRejected))
    #expect(isFailed(try await waitFor(client, \.isTerminal)))
  }

  @Test("should not let silent, junk and wrong-proof connections burn the code")
  func silentAndJunkConnectionsDoNotBurnTheCode() async throws {
    let server = rig.server(ttl: .seconds(8), handshake: .seconds(10))
    let qr = try await server.open()
    let endpoint = try rig.endpoint(of: qr)
    let silent = try RawPeer(port: endpoint.port)
    let junk = try RawPeer(port: endpoint.port)
    junk.send([0x00, 0x0F, 0x42, 0x40])  // a length of 1 000 000
    #expect(junk.read() == .end)  // closed, nothing sent back
    let wrongProof = try RawPeer(port: endpoint.port)
    wrongProof.send(frame(PairingCrypto.generateKeyPair().publicKey))
    wrongProof.send(frame([UInt8](repeating: 0, count: 32)))
    #expect(wrongProof.read() == .end)
    let client = rig.client()
    try await client.connect(qr: qr)
    let sas = try #require(pairedSas(client.state))
    #expect(sas == pairedSas(try await waitFor(server, isPaired)))
    #expect(server.confirmSas(sas))
    _ = try await server.awaitChannel()
    _ = try await client.awaitChannel()
    silent.close()
    server.cancel()
  }

  @Test("should close the 33rd attempt at once, with the right code")
  func theAttemptCapIsEnforced() async throws {
    let server = rig.server()
    let qr = try await server.open()
    let endpoint = try rig.endpoint(of: qr)
    for _ in 0..<TransferServer.maxAttempts {
      let peer = try RawPeer(port: endpoint.port)
      peer.send([0x00, 0x0F, 0x42, 0x40])
      #expect(peer.read() == .end)
    }
    let client = rig.client()
    // The server closes without reading, so the client's proof meets either the open connection
    // (it pairs, then sees the close) or the reset that follows the close (the write fails). Both
    // are the peer closing on us, and both end in peerClosed.
    do {
      try await client.connect(qr: qr)
    } catch let error as DeviceTransferException {
      #expect(error.failure == .peerClosed)
    }
    #expect(try await waitFor(client, \.isTerminal) == .failed(.peerClosed))
    #expect(isListening(server.state))
    server.cancel()
  }

  @Test("should close a fifth concurrent connection at once")
  func theConcurrencyCapIsEnforced() async throws {
    let server = rig.server(ttl: .seconds(8), handshake: .seconds(10))
    let endpoint = try rig.endpoint(of: try await server.open())
    let held = try (0..<TransferServer.maxConcurrent).map { _ in
      try RawPeer(port: endpoint.port)
    }
    try #require(await waitUntil { server.activeHandshakes == TransferServer.maxConcurrent })
    let extra = try RawPeer(port: endpoint.port)
    #expect(extra.read() == .end)
    for peer in held { peer.close() }
    server.cancel()
  }

  @Test("should refuse a listener that answers with another key's tag")
  func aListenerThatAnswersWithAnotherKeysTagIsRefused() async throws {
    let oldKeys = PairingCrypto.generateKeyPair()
    let listener = try RawListener()
    let qr = TransferQrPayload(
      addrs: [TransferEndpoint(address: loopback, port: listener.port)], pk: oldKeys.publicKey,
      sid: [UInt8](repeating: 4, count: 16),
      psk: SecretBytes(copying: [UInt8](repeating: 5, count: 16)),
      expMillis: rig.wallClock.currentTimeMillis + 60_000
    ).encode()
    let fake = Task.detached {
      guard let peer = listener.accept() else { return false }
      _ = peer.readFrame()  // pk_new
      _ = peer.readFrame()  // proof
      let otherKey = PairingCrypto.randomSecret(32)
      return peer.send(frame(PairingCrypto.confirmTag(key: otherKey)))
    }
    let client = rig.client()
    try await client.connect(qr: qr)
    #expect(try await waitFor(client, \.isTerminal) == .failed(.authFailed))
    #expect(await fake.value)
  }

  @Test("should list no loopback address, and none on an excluded interface")
  func excludedInterfacesAreNotListened() {
    let interfaces = LocalAddresses.systemInterfaces()
    let all = LocalAddresses.ipv4(interfaces, excluding: [])
    let names = Set(interfaces.map(\.name))
    #expect(LocalAddresses.ipv4(interfaces, excluding: names).isEmpty)
    #expect(all.allSatisfy { !$0.isLoopback })
  }

  @Test("should refuse a second connection once the first paired")
  func aSecondConnectionIsRefused() async throws {
    let server = rig.server()
    let qr = try await server.open()
    let endpoint = try rig.endpoint(of: qr)
    let first = rig.client()
    try await first.connect(qr: qr)
    _ = try await waitFor(server, isPaired)
    // The listeners are closed: the connection is refused, or taken and closed, never answered.
    do {
      let second = try RawPeer(port: endpoint.port)
      #expect(second.read() == .end)
    } catch is RawPeer.Failure {
      // refused
    }
    server.cancel()
  }

  @Test("should expire a listener that nobody connected to")
  func theListenerExpires() async throws {
    let server = rig.server(ttl: .milliseconds(300))
    _ = try await server.open()
    try #require(await rig.clock.waitForSleepers(1))
    rig.clock.advance(by: .milliseconds(300))
    #expect(try await waitFor(server, \.isTerminal) == .failed(.expired))
    #expect(await failure { _ = try await server.awaitChannel() } == .expired)
  }

  @Test("should expire a SAS nobody confirmed")
  func anUnconfirmedSasExpires() async throws {
    let server = rig.server(confirm: .milliseconds(300))
    let client = rig.client()
    try await client.connect(qr: server.open())
    _ = try await waitFor(server, isPaired)
    try #require(await waitUntil { rig.clock.deadlines.contains(.at(.milliseconds(300))) })
    rig.clock.advance(by: .milliseconds(300))
    #expect(try await waitFor(server, \.isTerminal) == .failed(.expired))
    #expect(isFailed(try await waitFor(client, \.isTerminal)))
  }

  @Test("should fail both sides when the SAS is rejected")
  func rejectingTheSasFailsBothSides() async throws {
    let server = rig.server()
    let client = rig.client()
    try await client.connect(qr: server.open())
    _ = try await waitFor(server, isPaired)
    server.rejectSas()
    #expect(try await waitFor(server, \.isTerminal) == .failed(.sasRejected))
    #expect(isFailed(try await waitFor(client, \.isTerminal)))
  }

  @Test("should skip a dead address and pair on the live one")
  func theClientSkipsADeadAddressAndPairsOnTheLiveOne() async throws {
    let dead = TransferEndpoint(address: loopback, port: try deadPort())
    let server = rig.server(advertised: { [dead] + $0 })
    let qr = try await server.open()
    #expect(try rig.payload(of: qr).addrs.first == dead)
    let client = rig.client(connectTimeout: .milliseconds(500))
    try await client.connect(qr: qr)
    #expect(isPaired(client.state))
    #expect(pairedSas(try await waitFor(server, isPaired)) == pairedSas(client.state))
    server.cancel()
  }

  @Test(
    "refused only when every address refuses, unreachable when one does not answer",
    arguments: [false, true])
  func deadAddresses(oneSilent: Bool) async throws {
    var addrs = [TransferEndpoint(address: loopback, port: try deadPort())]
    // A private address nothing answers at, dialled first: its deadline is the only one to pass
    if oneSilent {
      addrs.insert(TransferEndpoint(address: TransferAddress(10, 255, 255, 1), port: 9), at: 0)
    }
    let qr = TransferQrPayload(
      addrs: addrs, pk: [UInt8](repeating: 1, count: 32), sid: [UInt8](repeating: 0, count: 16),
      psk: SecretBytes(copying: [UInt8](repeating: 0, count: 16)),
      expMillis: rig.wallClock.currentTimeMillis + 60_000
    ).encode()
    let client = rig.client(connectTimeout: .milliseconds(500))
    let expected: DeviceTransferFailure = oneSilent ? .unreachable : .refused
    let connecting = Task { await failure { try await client.connect(qr: qr) } }
    if oneSilent {
      #expect(await rig.clock.waitForSleepers(1))
      rig.clock.advance(by: .milliseconds(500))
    }
    #expect(await connecting.value == expected)
    #expect(client.state == .failed(expected))
  }

  @Test("should never dial a public address in the code")
  func aPublicAddressInTheCodeIsNeverDialled() async throws {
    let qr = TransferQrPayload(
      addrs: [TransferEndpoint(address: TransferAddress(8, 8, 8, 8), port: 80)],
      pk: [UInt8](repeating: 1, count: 32), sid: [UInt8](repeating: 0, count: 16),
      psk: SecretBytes(copying: [UInt8](repeating: 0, count: 16)),
      expMillis: rig.wallClock.currentTimeMillis + 60_000
    ).encode()
    let client = rig.client(policy: .privateLan)  // the production policy
    #expect(await failure { try await client.connect(qr: qr) } == .invalidQr)
  }

  @Test("should close the server side when the client cancels")
  func cancellingTheClientClosesTheServerSide() async throws {
    let server = rig.server()
    let client = rig.client()
    try await client.connect(qr: server.open())
    _ = try await waitFor(server, isPaired)
    client.cancel()
    #expect(client.state == .failed(.cancelled))
    #expect(try await waitFor(server, \.isTerminal) == .failed(.peerClosed))
  }

  @Test("should close the client side when the server cancels")
  func cancellingTheServerClosesTheClientSide() async throws {
    let server = rig.server()
    let client = rig.client()
    try await client.connect(qr: server.open())
    _ = try await waitFor(server, isPaired)
    server.cancel()
    #expect(server.state == .failed(.cancelled))
    #expect(isFailed(try await waitFor(client, \.isTerminal)))
  }

  @Test("should end the writer when the client cancels mid stream")
  func cancellingMidStreamEndsTheWriter() async throws {
    let server = rig.server()
    let client = rig.client()
    let sas = try await pair(server, client)
    #expect(server.confirmSas(sas))
    let out = try await server.awaitChannel()
    let inp = try await client.awaitChannel()
    client.cancel()
    let sink = out.stream
    let failed = try await onThread {
      let chunk = [UInt8](repeating: 0, count: 1 << 16)
      do {
        for _ in 0..<2_000 { try chunk.withUnsafeBytes { try sink.write($0) } }
        return false
      } catch {
        return true
      }
    }
    #expect(failed)
    #expect(isFailed(try await waitFor(server, \.isTerminal)))
    _ = inp
  }

  @Test("should refuse an oversized handshake frame, and answer nothing")
  func anOversizedHandshakeFrameIsRefused() async throws {
    let server = rig.server()
    let endpoint = try rig.endpoint(of: try await server.open())
    let peer = try RawPeer(port: endpoint.port)
    peer.send([0x00, 0x0F, 0x42, 0x40])
    #expect(peer.read() == .end)  // nothing sent back
    #expect(isListening(server.state))  // the code is not burned
    server.cancel()
  }

  @Test("should refuse a wrong psk before anything is sent")
  func aWrongPskIsRefusedBeforeAnythingIsSent() async throws {
    let server = rig.server()
    let qr = try await server.open()
    let endpoint = try rig.endpoint(of: qr)
    let keys = PairingCrypto.generateKeyPair()
    let peer = try RawPeer(port: endpoint.port)
    let transcript = PairingCrypto.transcript(qrBytes: Array(qr.utf8), pkNew: keys.publicKey)
    let wrong = SecretBytes(copying: [UInt8](repeating: 5, count: 16))
    peer.send(frame(keys.publicKey))
    peer.send(frame(PairingCrypto.proof(psk: wrong, transcript: transcript)))
    #expect(peer.read() == .end)
    #expect(isListening(server.state))
    server.cancel()
  }

  @Test("should show a man in the middle that relays a different SAS")
  func aManInTheMiddleThatRelaysIsCaughtByTheConfirmation() async throws {
    // The attacker holds the real QR (it leaked) and so passes the proof, but pairs with the old
    // phone using its own key; the new phone is shown a different key and refuses the tag.
    let server = rig.server()
    let qr = try await server.open()
    let payload = try rig.payload(of: qr)
    let endpoint = try #require(payload.addrs.first)
    let attacker = PairingCrypto.generateKeyPair()
    let peer = try RawPeer(port: endpoint.port)
    let transcript = PairingCrypto.transcript(qrBytes: Array(qr.utf8), pkNew: attacker.publicKey)
    peer.send(frame(attacker.publicKey))
    peer.send(frame(PairingCrypto.proof(psk: payload.psk, transcript: transcript)))
    let paired = try #require(pairedSas(try await waitFor(server, isPaired)))
    let attackerKey = try PairingCrypto.deriveSessionKey(
      ownPrivate: attacker, peerPublic: payload.pk, sid: payload.sid, transcript: transcript)
    #expect(PairingCrypto.sas(key: attackerKey) == paired)
    server.cancel()
  }

  @Test("should be single use")
  func serverIsSingleUse() async throws {
    let server = rig.server()
    _ = try await server.open()
    await #expect(throws: DeviceTransferUsageError.singleUse) { _ = try await server.open() }
    server.cancel()
  }
}

/// A port nothing listens on: a listener was there and is closed.
private func deadPort() throws -> UInt16 {
  let listener = try RawListener()
  let port = listener.port
  listener.close()
  return port
}
