import Foundation
import NyxDomain
import NyxFoundation
import NyxTestSupport
import NyxTransferProtocol
import Testing
import os

@testable import NyxDeviceTransfer

/// What the sessions do on iOS that nyx-android's loopback test does not reach: the deadlines of
/// Network.framework's connections, the blocking streams, and the Local Network check.
@Suite(.timeLimit(.minutes(2)))
struct TransferBehaviourTests {
  let rig = LoopbackRig()

  private func confirmed(_ server: TransferServer, _ client: TransferClient) async throws -> (
    TransferLink<any ArchiveByteSink>, TransferLink<any ArchiveByteSource>
  ) {
    try await client.connect(qr: server.open())
    let sas = try #require(pairedSas(client.state))
    _ = try await waitFor(server, isPaired)
    #expect(server.confirmSas(sas))
    return (try await server.awaitChannel(), try await client.awaitChannel())
  }

  @Test("should end a blocked read of the archive when the client cancels")
  func cancellingABlockedReadEndsIt() async throws {
    let server = rig.server()
    let client = rig.client()
    let (_, link) = try await confirmed(server, client)
    let source = link.stream
    let blocked = Task {
      try await onThread {
        var buffer = [UInt8](repeating: 0, count: 16)
        return try buffer.withUnsafeMutableBytes { try source.read(into: $0) }
      }
    }
    try #require(await rig.clock.waitForSleepers(1))  // the read's first-byte window

    client.cancel()

    await #expect(throws: DeviceTransferException.self) { try await blocked.value }
    #expect(client.state == .failed(.cancelled))
  }

  @Test("should fail the transfer when the archive stalls for the idle window")
  func idleWindowFailsTheTransfer() async throws {
    let server = rig.server()
    let client = rig.client(idle: .seconds(5))
    let (out, link) = try await confirmed(server, client)
    let sink = out.stream
    let source = link.stream
    try await onThread { try write(Data([1, 2, 3]), to: sink) }
    let stalled = Task {
      try await onThread {
        var buffer = [UInt8](repeating: 0, count: 16)
        let first = try buffer.withUnsafeMutableBytes { try source.read(into: $0) }
        let second = try buffer.withUnsafeMutableBytes { try source.read(into: $0) }
        return first + second
      }
    }
    try #require(await rig.clock.waitForSleepers(1))  // the second read's idle window
    rig.clock.advance(by: .seconds(5))

    await #expect(throws: DeviceTransferException(.timedOut)) { try await stalled.value }
    #expect(client.state == .failed(.timedOut))
  }

  @Test("should fail the transfer when no archive byte comes in the first-byte window")
  func firstByteWindowFailsTheTransfer() async throws {
    let server = rig.server()
    let client = rig.client(firstByte: .seconds(120))
    let (_, link) = try await confirmed(server, client)
    let source = link.stream
    let stalled = Task {
      try await onThread {
        var buffer = [UInt8](repeating: 0, count: 16)
        return try buffer.withUnsafeMutableBytes { try source.read(into: $0) }
      }
    }
    try #require(await rig.clock.waitForSleepers(1))
    rig.clock.advance(by: .seconds(120))

    await #expect(throws: DeviceTransferException(.timedOut)) { try await stalled.value }
    #expect(client.state == .failed(.timedOut))
  }

  @Test("should close the listeners a cancel left behind when it came during open")
  func cancelDuringOpenLeavesNoListener() async throws {
    // Given a Local Network check that is still under way
    let gate = TestGate()
    let server = rig.server(access: GatedLocalNetworkAccess(gate: gate))
    let opening = Task { try await server.open() }

    // When the session is cancelled meanwhile, and the check then answers
    server.cancel()
    gate.open()

    // Then the open ends cancelled, nothing is listening and no deadline of the code is running
    await #expect(throws: DeviceTransferException(.cancelled)) { try await opening.value }
    #expect(server.listenerCount == 0)
    #expect(rig.clock.sleeperCount == 0)
    #expect(server.state == .failed(.cancelled))
  }

  /// The secrets `open()` made, and what the psk held when it did.
  private final class SecretsProbe: Sendable {
    private let state = OSAllocatedUnfairLock<(secrets: PairingSecrets?, first: [UInt8])>(
      uncheckedState: (nil, []))

    func record(_ secrets: PairingSecrets) {
      let first = secrets.psk.withUnsafeBytes { Array($0) }
      state.withLockUnchecked { $0 = (secrets, first) }
    }

    var first: [UInt8] { state.withLockUnchecked { $0.first } }

    /// The psk as it is now.
    var current: [UInt8]? {
      state.withLockUnchecked { $0.secrets }?.psk.withUnsafeBytes { Array($0) }
    }
  }

  /// A wall clock that cancels `server` as it is first read, which `open()` does between its last
  /// check of the session and the start of its task.
  private struct CancellingClock: NyxClock {
    let base: ManualClock
    let onRead: @Sendable () -> Void

    var monotonicNow: ContinuousClock.Instant { base.monotonicNow }

    var wallNow: Date {
      onRead()
      return base.wallNow
    }
  }

  @Test("should wipe the psk of a session cancelled after its code was built, before its task ran")
  func cancelBeforeTheTaskStartsWipesThePsk() async throws {
    let probe = SecretsProbe()
    let box = OSAllocatedUnfairLock<TransferServer?>(uncheckedState: nil)
    let clock = CancellingClock(base: rig.wallClock) { box.withLockUnchecked { $0 }?.cancel() }
    let server = TransferServer(
      addressSource: { [loopback] }, access: FixedLocalNetworkAccess(), clock: rig.clock,
      wallClock: clock, policy: allowLoopback, ttl: .seconds(5),
      onSecrets: { probe.record($0) })
    box.withLockUnchecked { $0 = server }

    await #expect(throws: DeviceTransferException(.cancelled)) { try await server.open() }

    // The psk was a real one, and the task that was cancelled before it started still ran to wipe it
    #expect(probe.first.contains { $0 != 0 })
    #expect(await waitUntil { probe.current?.allSatisfy { $0 == 0 } == true })
    #expect(server.listenerCount == 0)
    #expect(server.state == .failed(.cancelled))
  }

  @Test("should wipe the psk of a session cancelled while its listeners were being bound")
  func cancelDuringTheBindsWipesThePsk() async throws {
    let probe = SecretsProbe()
    let gate = TestGate()
    let server = rig.server(
      access: GatedLocalNetworkAccess(gate: gate), onSecrets: { probe.record($0) })
    let opening = Task { try await server.open() }
    server.cancel()
    gate.open()

    await #expect(throws: DeviceTransferException(.cancelled)) { try await opening.value }

    #expect(probe.first.contains { $0 != 0 })
    #expect(probe.current?.allSatisfy { $0 == 0 } == true)
    #expect(server.listenerCount == 0)
  }

  @Test("should not send the proof of a client that was cancelled before its dial succeeded")
  func cancelledClientSendsNoProof() async throws {
    // Given a listening phone and a client that was cancelled as it started to dial
    let server = rig.server()
    let qr = try await server.open()
    let client = rig.client()
    client.cancel()

    // When the dial then succeeds
    await #expect(throws: DeviceTransferException(.cancelled)) { try await client.connect(qr: qr) }

    // Then the connection is closed with nothing said on it: the old phone never pairs
    try #require(await waitUntil { server.activeHandshakes == 0 })
    if case .listening = server.state {
    } else {
      Issue.record("the old phone left listening: \(server.state)")
    }
    server.cancel()
  }

  @Test("should keep the client's dial off cellular and VPN interfaces")
  func dialAvoidsCellularAndVpn() {
    #expect(TransferConnection.dialParameters().prohibitedInterfaceTypes == [.cellular, .other])
  }

  @Test("should close a connection that stays silent for the handshake window")
  func handshakeWindowClosesASilentConnection() async throws {
    let server = rig.server(ttl: .seconds(60), handshake: .seconds(5))
    let endpoint = try rig.endpoint(of: try await server.open())
    let silent = try RawPeer(port: endpoint.port)
    try #require(await waitUntil { server.activeHandshakes == 1 })
    try #require(await rig.clock.waitForSleepers(2))  // the code's window and the handshake's

    rig.clock.advance(by: .seconds(5))

    #expect(silent.read() == .end)
    #expect(isListening(server.state))
    server.cancel()
  }

  @Test("should fail with no network when the Local Network permission is refused")
  func deniedLocalNetworkIsNoNetwork() async throws {
    let server = rig.server(access: FixedLocalNetworkAccess(status: .denied))
    #expect(await failure { _ = try await server.open() } == .noNetwork)
    #expect(server.state == .failed(.noNetwork))
  }

  @Test("should go on when the Local Network check cannot tell")
  func unverifiedLocalNetworkGoesOn() async throws {
    let server = rig.server(access: FixedLocalNetworkAccess(status: .unverified))
    _ = try await server.open()
    #expect(isListening(server.state))
    server.cancel()
  }

  @Test("should fail with no network when no address is allowed")
  func noAllowedAddressIsNoNetwork() async throws {
    let server = rig.server(addresses: [TransferAddress(8, 8, 8, 8)], policy: .privateLan)
    #expect(await failure { _ = try await server.open() } == .noNetwork)
    #expect(await failure { _ = try await server.awaitChannel() } == .noNetwork)
  }

  @Test("should run onFinished once, when the session ends")
  func onFinishedRunsOnce() async throws {
    let finished = Counter()
    let server = rig.server(onFinished: { finished.increment() })
    _ = try await server.open()
    #expect(finished.value == 0)
    server.cancel()
    server.cancel()
    #expect(finished.value == 1)
  }

  @Test("should run onFinished for the client after the acknowledgement")
  func clientOnFinishedAfterTheAck() async throws {
    let finished = Counter()
    let server = rig.server()
    let client = rig.client(onFinished: { finished.increment() })
    let (out, link) = try await confirmed(server, client)
    let sink = out.stream
    let source = link.stream
    try await onThread { try sink.close() }
    _ = try await onThread { try readAll(source) }
    #expect(finished.value == 0)

    try await client.sendImported()

    #expect(finished.value == 1)
    #expect(await server.awaitImported(timeout: .seconds(5)))
  }

  @Test("should refuse the acknowledgement before the archive was handed over")
  func sendImportedBeforeTheStream() async throws {
    let client = rig.client()
    #expect(await failure { try await client.sendImported() } == .protocolViolation)
  }

  @Test("should be single use on the client too")
  func clientIsSingleUse() async throws {
    let client = rig.client(policy: .privateLan)
    _ = await failure { try await client.connect(qr: "") }
    await #expect(throws: DeviceTransferUsageError.singleUse) {
      try await client.connect(qr: "")
    }
  }

  // MARK: - The Local Network check

  private let loopbackInterface = LocalAddresses.InterfaceAddress(
    name: "lo0", address: loopback, isUp: true, isLoopback: true,
    netmask: TransferAddress(255, 0, 0, 0))

  @Test("should report granted when a datagram to a neighbour of the phone goes out")
  func neighbourDialGrantsWhenTheDatagramGoesOut() async {
    let access = NeighbourDialLocalNetworkAccess(
      clock: rig.clock, interfaces: { [loopbackInterface] in [loopbackInterface] })
    #expect(await access.status(for: [loopback]) == .granted)
  }

  @Test("should not tell without an address, a netmask or a neighbour")
  func neighbourDialNeedsASubnet() async {
    let noMask = LocalAddresses.InterfaceAddress(
      name: "en0", address: loopback, isUp: true, isLoopback: false)
    let single = LocalAddresses.InterfaceAddress(
      name: "en0", address: loopback, isUp: true, isLoopback: false,
      netmask: TransferAddress(255, 255, 255, 255))
    #expect(await NeighbourDialLocalNetworkAccess(clock: rig.clock).status(for: []) == .unverified)
    for interface in [noMask, single] {
      let access = NeighbourDialLocalNetworkAccess(
        clock: rig.clock, interfaces: { [interface] in [interface] })
      #expect(await access.status(for: [loopback]) == .unverified)
    }
    let elsewhere = NeighbourDialLocalNetworkAccess(clock: rig.clock, interfaces: { [] })
    #expect(await elsewhere.status(for: [loopback]) == .unverified)
  }

  @Test("should tell a refusal of the policy from any other failure of the datagram")
  func neighbourDialReadsTheError() {
    #expect(NeighbourDialLocalNetworkAccess.status(of: .dns(-65570)) == .denied)
    #expect(NeighbourDialLocalNetworkAccess.status(of: .dns(-65537)) == .unverified)
    #expect(NeighbourDialLocalNetworkAccess.status(of: .posix(.EHOSTUNREACH)) == .unverified)
    #expect(NeighbourDialLocalNetworkAccess.status(of: .posix(.EPERM)) == .unverified)
  }

  @Test(
    "should pick a host of the subnet other than the phone, the subnet itself and its broadcast")
  func neighbourOfAnAddress() {
    let c24 = TransferAddress(255, 255, 255, 0)
    func neighbour(_ address: TransferAddress, _ mask: TransferAddress) -> TransferAddress? {
      NeighbourDialLocalNetworkAccess.neighbour(of: address, mask: mask)
    }
    #expect(neighbour(TransferAddress(192, 168, 1, 20), c24) == TransferAddress(192, 168, 1, 21))
    #expect(neighbour(TransferAddress(192, 168, 1, 21), c24) == TransferAddress(192, 168, 1, 20))
    #expect(neighbour(TransferAddress(192, 168, 1, 1), c24) == TransferAddress(192, 168, 1, 3))
    #expect(neighbour(TransferAddress(192, 168, 1, 254), c24) == TransferAddress(192, 168, 1, 252))
    #expect(
      neighbour(TransferAddress(172, 20, 10, 1), TransferAddress(255, 255, 255, 240))
        == TransferAddress(172, 20, 10, 3))
    #expect(
      neighbour(TransferAddress(10, 0, 3, 7), TransferAddress(255, 255, 252, 0))
        == TransferAddress(10, 0, 3, 6))
    #expect(neighbour(TransferAddress(192, 168, 1, 20), TransferAddress(255, 255, 255, 255)) == nil)
    #expect(neighbour(TransferAddress(192, 168, 1, 2), TransferAddress(255, 255, 255, 254)) == nil)
    #expect(neighbour(TransferAddress(192, 168, 1, 2), TransferAddress(255, 255, 255, 252)) == nil)
    #expect(neighbour(TransferAddress(192, 168, 1, 20), TransferAddress(255, 0, 255, 0)) == nil)
  }

  @Test("should keep a dial waiting on an unreachable network, and end it on a refusal")
  func waitingAnswers() {
    for code in [POSIXErrorCode.ENETDOWN, .ENETUNREACH, .EHOSTUNREACH, .EHOSTDOWN, .ETIMEDOUT] {
      #expect(TransferConnection.answer(toWaiting: .posix(code)) == .retrying, "\(code)")
    }
    #expect(TransferConnection.answer(toWaiting: .posix(.ECONNREFUSED)) == .refused)
    #expect(TransferConnection.answer(toWaiting: .dns(-65570)) == .policyDenied)
    #expect(TransferConnection.answer(toWaiting: .dns(-65537)) == .retrying)
  }
}

private final class Counter: Sendable {
  private let count = OSAllocatedUnfairLock(initialState: 0)

  func increment() { count.withLock { $0 += 1 } }

  var value: Int { count.withLock { $0 } }
}
