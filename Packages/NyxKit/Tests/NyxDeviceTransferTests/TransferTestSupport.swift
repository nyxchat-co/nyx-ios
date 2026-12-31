import Foundation
import NyxDomain
import NyxFoundation
import NyxTestSupport
import NyxTransferProtocol
import Testing

@testable import NyxDeviceTransfer

/// 127.0.0.1, the address every session of these tests listens on or dials.
let loopback = TransferAddress(127, 0, 0, 1)

/// The policy of the production code with loopback let through, which nyx-android's tests inject
/// the same way.
let allowLoopback = AddressPolicy { $0.isLoopback || AddressPolicy.privateLan.allows($0) }

/// A `LocalNetworkAccess` that answers `status`.
struct FixedLocalNetworkAccess: LocalNetworkAccess {
  var status: LocalNetworkStatus = .granted

  func status(for addresses: [TransferAddress]) async -> LocalNetworkStatus { status }
}

/// A Local Network check that answers granted once `gate` opens.
struct GatedLocalNetworkAccess: LocalNetworkAccess {
  let gate: TestGate

  func status(for addresses: [TransferAddress]) async -> LocalNetworkStatus {
    try? await gate.wait()
    return .granted
  }
}

/// What every test of the sessions needs: a virtual clock for the deadlines, a wall clock at now,
/// and the two sides built with the loopback policy.
final class LoopbackRig: Sendable {
  let clock = TestClock()
  let wallClock: ManualClock

  init(wall: Date = Date()) {
    wallClock = ManualClock(wall: wall)
  }

  func server(
    ttl: Duration = .seconds(5), confirm: Duration = .seconds(5),
    handshake: Duration = TransferServer.handshake,
    access: any LocalNetworkAccess = FixedLocalNetworkAccess(),
    addresses: [TransferAddress] = [loopback], policy: AddressPolicy = allowLoopback,
    advertised: @escaping @Sendable ([TransferEndpoint]) -> [TransferEndpoint] = { $0 },
    pairingInputs: PairingInputs? = nil,
    onFinished: @escaping @Sendable () -> Void = {},
    onSecrets: @escaping @Sendable (PairingSecrets) -> Void = { _ in },
    skipSas: Bool = false
  ) -> TransferServer {
    TransferServer(
      addressSource: { addresses }, access: access, clock: clock, wallClock: wallClock,
      policy: policy, ttl: ttl, confirm: confirm, handshake: handshake,
      onFinished: onFinished, advertised: advertised, pairingInputs: pairingInputs,
      onSecrets: onSecrets, skipSas: skipSas)
  }

  func client(
    connectTimeout: Duration = .seconds(3), idle: Duration = .seconds(5),
    firstByte: Duration = TransferClient.firstByte, policy: AddressPolicy = allowLoopback,
    onFinished: @escaping @Sendable () -> Void = {},
    target: @escaping @Sendable (TransferEndpoint) -> TransferEndpoint = { $0 },
    pairingKeys: PairingCrypto.KeyPair? = nil,
    skipSas: Bool = false,
    networks: (@Sendable () async -> [LocalNetwork])? = nil
  ) -> TransferClient {
    TransferClient(
      clock: clock, wallClock: wallClock, policy: policy, connectTimeout: connectTimeout,
      idle: idle, firstByte: firstByte, onFinished: onFinished, target: target,
      pairingKeys: pairingKeys, skipSas: skipSas, networks: networks)
  }

  /// The first endpoint of `qr`.
  func endpoint(of qr: String) throws -> TransferEndpoint {
    let payload = try #require(
      TransferQrPayload.parse(qr, nowMillis: wallClock.currentTimeMillis, policy: allowLoopback))
    return try #require(payload.addrs.first)
  }

  /// The parsed `qr`.
  func payload(of qr: String) throws -> TransferQrPayload {
    try #require(
      TransferQrPayload.parse(qr, nowMillis: wallClock.currentTimeMillis, policy: allowLoopback))
  }
}

/// Waits, within a real-time limit, until `session`'s state satisfies `check`, and returns it.
func waitFor(
  _ session: any TransferSession, sourceLocation: SourceLocation = #_sourceLocation,
  _ check: @escaping @Sendable (DeviceTransferState) -> Bool
) async throws -> DeviceTransferState {
  try #require(
    await waitUntil { check(session.state) },
    "state stayed \(session.state)", sourceLocation: sourceLocation)
  return session.state
}

func isPaired(_ state: DeviceTransferState) -> Bool {
  if case .paired = state { return true }
  return false
}

func isListening(_ state: DeviceTransferState) -> Bool {
  if case .listening = state { return true }
  return false
}

func isFailed(_ state: DeviceTransferState) -> Bool {
  if case .failed = state { return true }
  return false
}

func pairedSas(_ state: DeviceTransferState) -> String? {
  if case .paired(let sas) = state { return sas }
  return nil
}

/// The failure `block` throws as a `DeviceTransferException`, or nil.
func failure(of block: () async throws -> Void) async -> DeviceTransferFailure? {
  do {
    try await block()
    return nil
  } catch let error as DeviceTransferException {
    return error.failure
  } catch {
    return nil
  }
}

/// Runs `body` on a thread of its own, which may block: the archive streams are blocking calls
/// that must not take a thread of the cooperative pool, as they do not in the app.
func onThread<T: Sendable>(_ body: @escaping @Sendable () throws -> T) async throws -> T {
  try await withCheckedThrowingContinuation { continuation in
    let thread = Thread {
      continuation.resume(with: Result { try body() })
    }
    thread.stackSize = 1 << 20
    thread.start()
  }
}

/// Everything `source` reads, up to its end.
func readAll(_ source: any ArchiveByteSource) throws -> Data {
  var all = Data()
  var buffer = [UInt8](repeating: 0, count: 1 << 16)
  while true {
    let count = try buffer.withUnsafeMutableBytes { try source.read(into: $0) }
    if count == 0 { return all }
    all.append(contentsOf: buffer[..<count])
  }
}

/// Writes `data` to `sink` in chunks of 64 KiB.
func write(_ data: Data, to sink: any ArchiveByteSink, chunk: Int = 1 << 16) throws {
  var offset = 0
  while offset < data.count {
    let end = min(offset + chunk, data.count)
    try data[offset..<end].withUnsafeBytes { try sink.write($0) }
    offset = end
  }
}

/// A pseudo-random sequence of bytes that is the same on every run.
func repeatableBytes(count: Int, seed: UInt64) -> Data {
  var state = seed
  return Data(
    (0..<count).map { _ in
      state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
      return UInt8(truncatingIfNeeded: state >> 33)
    })
}

/// A frame as a peer writes it.
func frame(_ payload: [UInt8]) -> [UInt8] { TransferFraming.frame(payload) }

/// The SAS that is not `sas`.
func wrongSas(_ sas: String) -> String { sas == "000000" ? "000001" : "000000" }

extension SecretBytes {
  /// The bytes as an array, for a test to compare.
  var array: [UInt8] { withUnsafeBytes { Array($0) } }
}

/// Hex text and the bytes it stands for.
enum Hex {
  static func bytes(_ text: String) -> [UInt8] {
    let digits = Array(text.utf8)
    return stride(from: 0, to: digits.count, by: 2).map { index in
      let pair = String(decoding: digits[index..<(index + 2)], as: UTF8.self)
      guard let byte = UInt8(pair, radix: 16) else { preconditionFailure("not hex: \(pair)") }
      return byte
    }
  }
}
