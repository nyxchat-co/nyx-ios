import Foundation
import NyxDomain
import NyxFoundation
import NyxNetwork
import NyxTransferProtocol
import os

/// A secret handed from one task of a session to the next, never used by both at once.
private final class SecretBox: @unchecked Sendable {
  let secret: SecretBytes

  init(_ secret: SecretBytes) {
    self.secret = secret
  }
}

/// The new phone's side of a device-to-device transfer. One instance is one session.
///
/// `connect(qr:)` parses the scanned QR text (refusing anything `policy` does not allow), dials
/// each address with a `connectTimeout` (3 s) deadline, sends `pk_new` and `HMAC(psk, transcript)`,
/// derives K and moves to `paired(sas)`: show the six digits for the old phone's user to type. A
/// background task then waits for the old phone's confirmation tag (sent once that entry matched)
/// and checks it against K; a mismatch, which is what a man in the middle causes, ends in
/// `failed(.authFailed)`. `awaitChannel()` returns the archive key (never K) and the stream
/// carrying the archive (`streaming`); end of stream ends the session in `done`, with the
/// connection still open. After the import is committed call `sendImported()`; otherwise
/// `cancel()` closes the connection. The first byte of the archive may take up to `firstByte`
/// (the old phone is still exporting); after it, a read that waits longer than `idle` fails the
/// transfer. Every deadline is on `clock`.
///
/// `onFinished` runs once when the session is over (failed, cancelled, or after `sendImported()`).
///
/// With `networks`, for a dial nobody started, only an address inside one of them is dialled: one
/// outside all of them belongs to a stranger there, or would take the dial through a tunnel. It is
/// nil for the transfer a person scans the code of.
final class TransferClient: TransferReceiver, @unchecked Sendable {
  static let connectTimeout: Duration = .milliseconds(3_000)

  /// After the first byte, a read on the archive stream that waits longer than this fails the
  /// transfer.
  static let idle: Duration = .milliseconds(30_000)

  /// The wait for the first archive byte, while the old phone is still exporting.
  static let firstByte: Duration = .milliseconds(120_000)

  private struct Guarded {
    var used = false
    var handedOver = false
    var connection: TransferConnection?
    var ackKey: SecretBytes?
    var confirmTask: Task<Void, Never>?
  }

  private let clock: any Clock<Duration>
  private let wallClock: any NyxClock
  private let policy: AddressPolicy
  private let connectTimeout: Duration
  private let confirmWindow: Duration
  private let idleWindow: Duration
  private let firstByteWindow: Duration
  private let target: @Sendable (TransferEndpoint) -> TransferEndpoint
  private let pairingKeys: PairingCrypto.KeyPair?
  private let skipSas: Bool
  private let networks: (@Sendable () async -> [LocalNetwork])?

  private let session: SessionState
  private let guarded = OSAllocatedUnfairLock(uncheckedState: Guarded())
  private let channel = AsyncOneShot<
    Result<TransferLink<any ArchiveByteSource>, DeviceTransferException>
  >()

  /// - Parameters:
  ///   - target: where an endpoint of the code is dialled. A test maps the addresses of a recorded
  ///     code to its own listener. Production dials the endpoint as it is.
  ///   - pairingKeys: a fixed key pair, for a test to replay a recorded session. Production draws
  ///     one.
  init(
    clock: any Clock<Duration> = ContinuousClock(),
    wallClock: any NyxClock = SystemClock(),
    policy: AddressPolicy = .privateLan,
    connectTimeout: Duration = TransferClient.connectTimeout,
    confirm: Duration = TransferServer.confirm,
    idle: Duration = TransferClient.idle,
    firstByte: Duration = TransferClient.firstByte,
    onFinished: @escaping @Sendable () -> Void = {},
    target: @escaping @Sendable (TransferEndpoint) -> TransferEndpoint = { $0 },
    pairingKeys: PairingCrypto.KeyPair? = nil,
    skipSas: Bool = false,
    networks: (@Sendable () async -> [LocalNetwork])? = nil
  ) {
    self.clock = clock
    self.wallClock = wallClock
    self.policy = policy
    self.connectTimeout = connectTimeout
    confirmWindow = confirm
    idleWindow = idle
    firstByteWindow = firstByte
    self.target = target
    self.pairingKeys = pairingKeys
    self.skipSas = skipSas
    self.networks = networks
    session = SessionState(onFinished: onFinished)
  }

  var state: DeviceTransferState { session.value }

  func observeState() -> AsyncStream<DeviceTransferState> { session.observe() }

  // MARK: - Connect

  /// Connects and pairs. Returns at `paired`.
  ///
  /// - Throws: `DeviceTransferException`, also the `failed` state; and
  ///   `DeviceTransferUsageError.singleUse` when the session was used before.
  func connect(qr: String) async throws {
    let first = guarded.withLockUnchecked { guarded in
      defer { guarded.used = true }
      return !guarded.used
    }
    guard first else { throw DeviceTransferUsageError.singleUse }
    session.advance(.connecting)
    var payload: TransferQrPayload?
    var key: SecretBytes?
    defer {
      key?.wipe()
      payload?.wipe()
    }
    do {
      guard
        let parsed = TransferQrPayload.parse(
          qr, nowMillis: wallClock.currentTimeMillis, policy: policy)
      else { throw DeviceTransferException(.invalidQr) }
      payload = parsed
      let connection = try await dial(parsed)
      // A `cancel()` while the dial was under way has closed what it knew of: the proof of a
      // session that is over is never sent.
      if session.value.isTerminal {
        connection.cancel()
        throw DeviceTransferException(.cancelled)
      }
      let keys = pairingKeys ?? PairingCrypto.generateKeyPair()
      let transcript = PairingCrypto.transcript(qrBytes: Array(qr.utf8), pkNew: keys.publicKey)
      let proof = PairingCrypto.proof(psk: parsed.psk, transcript: transcript)
      do {
        try await connection.writeFrame(keys.publicKey)
        try await connection.writeFrame(proof)
      } catch is DeviceTransferException {
        // The dial succeeded and nothing was read yet: a write that fails means the listener
        // closed on us.
        throw DeviceTransferException(.peerClosed)
      }
      let derived: SecretBytes
      do {
        derived = try PairingCrypto.deriveSessionKey(
          ownPrivate: keys, peerPublic: parsed.pk, sid: parsed.sid, transcript: transcript)
      } catch {
        throw DeviceTransferException(.authFailed)
      }
      key = derived
      let sas = PairingCrypto.sas(key: derived)
      let expectedTag = PairingCrypto.confirmTag(key: derived)
      let archiveKey = SecretBox(PairingCrypto.archiveKey(key: derived))
      guarded.withLockUnchecked { $0.ackKey = PairingCrypto.ackKey(key: derived) }
      session.advance(.paired(sas: skipSas ? "" : sas))
      let task = Task { await awaitConfirmation(connection, expectedTag, archiveKey) }
      guarded.withLockUnchecked { $0.confirmTask = task }
    } catch let error as DeviceTransferException {
      failAndClose(error.failure)
      throw error
    } catch is CancellationError {
      failAndClose(.cancelled)
      throw CancellationError()
    }
  }

  /// Dials each address of the code in turn. A dial that the system's local network policy refused
  /// ends the attempt with `noNetwork`: the other addresses are on the same network.
  private func dial(_ payload: TransferQrPayload) async throws -> TransferConnection {
    let near = await networks?()
    var dialled = 0
    var refusals = 0
    for endpoint in payload.addrs {
      if let near, !near.contains(where: { $0.holds(endpoint.address) }) { continue }
      guard let connection = TransferConnection.dial(target(endpoint), clock: clock) else {
        continue
      }
      guarded.withLockUnchecked { $0.connection = connection }
      // A `cancel()` before the connection was kept had no connection to close
      if session.value.isTerminal {
        connection.cancel()
        throw DeviceTransferException(.cancelled)
      }
      connection.start()
      let timer = DeadlineTimer(after: connectTimeout, clock: clock) { connection.expire() }
      let ready = await connection.awaitReady()
      timer.cancel()
      if ready { return connection }
      let denied = connection.isPolicyDenied
      dialled += 1
      if connection.isRefused { refusals += 1 }
      connection.cancel()
      if session.value.isTerminal { throw DeviceTransferException(.cancelled) }
      try Task.checkCancellation()
      if denied { throw DeviceTransferException(.noNetwork) }
    }
    throw DeviceTransferException(dialled > 0 && refusals == dialled ? .refused : .unreachable)
  }

  /// Waits for the old phone's confirmation tag and hands the channel over.
  private func awaitConfirmation(
    _ connection: TransferConnection, _ expectedTag: [UInt8], _ archiveKey: SecretBox
  ) async {
    defer { archiveKey.secret.wipe() }
    do {
      let tag = try await connection.withDeadline(confirmWindow) {
        try await connection.readFrame(timeoutFailure: .expired)
      }
      guard PairingCrypto.constantTimeEquals(expectedTag, tag) else {
        throw DeviceTransferException(.authFailed)
      }
      session.advance(.confirmed)
      let input = TrackedInput(
        connection: connection, clock: clock, firstByte: firstByteWindow, idle: idleWindow,
        onBytes: { [session] in session.advanceStreaming($0) },
        onEnd: { [session] in session.setDone() },
        onError: { [weak self] failure in
          self?.failAndClose(failure == .timedOut ? .timedOut : .peerClosed)
        })
      session.advance(.streaming(bytes: 0))
      guarded.withLockUnchecked { $0.handedOver = true }
      let copy = archiveKey.secret.copy()
      if !channel.complete(.success(TransferLink(key: copy, stream: input))) { copy.wipe() }
    } catch let error as DeviceTransferException {
      failAndClose(error.failure)
    } catch {
      failAndClose(.cancelled)
    }
  }

  /// Waits for the old phone's confirmation and returns the link; the caller wipes the key and
  /// closes the stream.
  func awaitChannel() async throws -> TransferLink<any ArchiveByteSource> {
    try await channel.value().get()
  }

  // MARK: - The end

  /// Tells the old phone the import is committed: sends `HMAC(ackKey, "nyx-transfer-v1 imported")`
  /// and closes the connection. Call it only after the import succeeded; the old phone retires on
  /// it.
  ///
  /// A tag that could not be written leaves the session open, so the caller may try again until
  /// it gives up with `cancel()`.
  ///
  /// - Throws: `DeviceTransferException` when the session failed or the tag could not be sent.
  func sendImported() async throws {
    let taken = guarded.withLockUnchecked { guarded -> (TransferConnection, SecretBytes)? in
      guard guarded.handedOver, let connection = guarded.connection, let key = guarded.ackKey,
        !isFailed
      else { return nil }
      return (connection, key)
    }
    guard let (connection, key) = taken else { throw DeviceTransferException(.protocolViolation) }
    do {
      try await connection.writeFrame(PairingCrypto.ackTag(ackKey: key))
    } catch is DeviceTransferException {
      throw DeviceTransferException(.io)
    }
    guarded.withLockUnchecked { $0.ackKey = nil }
    key.wipe()
    connection.cancel()
    session.finish()
  }

  /// Closes the connection and ends the session in `failed(.cancelled)`.
  func cancel() {
    failAndClose(.cancelled)
    guarded.withLockUnchecked { $0.confirmTask }?.cancel()
  }

  private var isFailed: Bool {
    if case .failed = session.value { return true }
    return false
  }

  private func failAndClose(_ reason: DeviceTransferFailure) {
    _ = session.fail(reason)
    channel.complete(.failure(DeviceTransferException(reason)))
    let (connection, key) = guarded.withLockUnchecked { guarded in
      defer { guarded.ackKey = nil }
      return (guarded.connection, guarded.ackKey)
    }
    connection?.cancel()
    key?.wipe()
    session.finish()
  }
}
