import Foundation
import NyxDomain
import NyxFoundation
import NyxNetwork
import NyxTransferProtocol
import os

/// The key material of one session, fixed instead of drawn: the seam a test uses to replay the
/// bytes of a recorded session. Production draws every value anew.
struct PairingInputs: Sendable {
  var keys: PairingCrypto.KeyPair
  var sid: [UInt8]
  var psk: [UInt8]
}

/// The secrets of a session, in one place that wipes them: a session's tasks hold them one after
/// the other, never at once.
final class PairingSecrets: @unchecked Sendable {
  let keys: PairingCrypto.KeyPair
  let sid: [UInt8]
  let psk: SecretBytes

  init(_ inputs: PairingInputs?) {
    if let inputs {
      keys = inputs.keys
      sid = inputs.sid
      psk = SecretBytes(copying: inputs.psk)
    } else {
      keys = PairingCrypto.generateKeyPair()
      sid = PairingCrypto.randomBytes(16)
      psk = PairingCrypto.randomSecret(16)
    }
  }

  func wipe() {
    psk.wipe()
  }
}

/// The old phone's side of a device-to-device transfer. One instance is one session and cannot be
/// reused.
///
/// Flow: `open()` returns the QR text and starts listening (`listening`). Connections are handled
/// until the first one presents a valid proof (`HMAC(psk, transcript)`, see `PairingCrypto`);
/// then every listener closes and the others are dropped. A connection that is silent, sends junk
/// or a wrong proof is closed and listening goes on, so a stranger on the LAN cannot burn the
/// code. The bounds: `handshake` per connection, `maxConcurrent` at once, `maxAttempts` in all
/// (further connections are closed at once). This side sends nothing before the proof verified.
/// Then the SAS exists (`paired`) and the session waits for the user to type the six digits the
/// new phone shows into `confirmSas(_:)`; three wrong entries, or `rejectSas()`, end it in
/// `failed(.sasRejected)`. On a right entry it sends the confirmation tag (`confirmed`) and
/// `awaitChannel()` returns the archive key and the stream for the archive (`streaming`). Closing
/// the stream half-closes the connection (`done`); `awaitImported(timeout:)` then waits for the new
/// phone's completion acknowledgement. Any mismatch, timeout or `cancel()` closes the connection
/// and ends in `failed`.
///
/// **Binding.** One listener per address of `addressSource` that `policy` allows, each bound to
/// its address. The source decides which interfaces count: on a device it is
/// `LocalAddresses.source`, which skips loopback and any interface on a cellular or VPN network,
/// so no listener is reachable from the internet through the carrier or a tunnel.
///
/// **Time.** The code lives `ttl` (120 s) from `open()`: listening and the handshake must end by
/// then. The SAS wait has its own `confirm`. The archive stream has no write timeout; `cancel()`
/// or the peer closing ends it. Every deadline is on `clock`.
///
/// `onFinished` runs once when the session is over (failed, cancelled, or after
/// `awaitImported(timeout:)`).
final class TransferServer: TransferSender, @unchecked Sendable {
  /// How long the user has to type the SAS once both sides hold a key.
  static let confirm: Duration = .milliseconds(120_000)

  /// Each connection has this long to present a valid proof.
  static let handshake: Duration = .milliseconds(5_000)
  static let maxConcurrent = 4
  static let maxAttempts = 32
  static let maxSasTries = 3

  private enum Decision: Sendable {
    case confirmed
    case rejected
    case peerGone
  }

  private struct Pending: Sendable {
    let connection: TransferConnection
    let pkNew: [UInt8]
  }

  /// What a handshake needs, known once the QR is built.
  private final class Handshake: @unchecked Sendable {
    let qrBytes: [UInt8]
    let psk: SecretBytes
    let winner = AsyncOneShot<Pending>()

    init(qrBytes: [UInt8], psk: SecretBytes) {
      self.qrBytes = qrBytes
      self.psk = psk
    }
  }

  private struct Guarded {
    var opened = false
    var handedOver = false
    var wrongEntries = 0
    var attempts = 0
    var active = 0
    var listeners: [TransferListener] = []
    var open: [ObjectIdentifier: TransferConnection] = [:]
    var handshake: Handshake?
    var connection: TransferConnection?
    var ackKey: SecretBytes?
    var runTask: Task<Void, Never>?
  }

  private let addressSource: @Sendable () async -> [TransferAddress]
  private let access: any LocalNetworkAccess
  private let clock: any Clock<Duration>
  private let wallClock: any NyxClock
  private let policy: AddressPolicy
  private let ttl: Duration
  private let confirmWindow: Duration
  private let handshakeWindow: Duration
  private let advertised: @Sendable ([TransferEndpoint]) -> [TransferEndpoint]
  private let pairingInputs: PairingInputs?
  private let onSecrets: @Sendable (PairingSecrets) -> Void
  private let skipSas: Bool

  private let session: SessionState
  private let guarded = OSAllocatedUnfairLock(uncheckedState: Guarded())
  private let decision = AsyncOneShot<Decision>()
  private let channel = AsyncOneShot<
    Result<TransferLink<any ArchiveByteSink>, DeviceTransferException>
  >()

  /// - Parameters:
  ///   - advertised: the endpoints to put in the QR, given the ones that are listening. A test puts
  ///     a dead endpoint first, or replaces them, to replay a recorded code. Production keeps them.
  ///   - pairingInputs: fixed keys, the session id and the psk, for a test to replay a recorded
  ///     session. Production draws them.
  ///   - onSecrets: told of the secrets of the session as `open()` makes them, for a test to look
  ///     at them later.
  ///   - skipSas: the link mode: the QR text reached the other device over an authenticated link
  ///     pair, not through a camera, so the proof the QR carries is the pairing and the six digits
  ///     are not compared. Never set for a transfer to a new phone.
  init(
    addressSource: @escaping @Sendable () async -> [TransferAddress],
    access: any LocalNetworkAccess = NeighbourDialLocalNetworkAccess(),
    clock: any Clock<Duration> = ContinuousClock(),
    wallClock: any NyxClock = SystemClock(),
    policy: AddressPolicy = .privateLan,
    ttl: Duration = .milliseconds(TransferQrPayload.ttlMillis),
    confirm: Duration = TransferServer.confirm,
    handshake: Duration = TransferServer.handshake,
    onFinished: @escaping @Sendable () -> Void = {},
    advertised: @escaping @Sendable ([TransferEndpoint]) -> [TransferEndpoint] = { $0 },
    pairingInputs: PairingInputs? = nil,
    onSecrets: @escaping @Sendable (PairingSecrets) -> Void = { _ in },
    skipSas: Bool = false
  ) {
    self.addressSource = addressSource
    self.access = access
    self.clock = clock
    self.wallClock = wallClock
    self.policy = policy
    self.ttl = ttl
    confirmWindow = confirm
    handshakeWindow = handshake
    self.advertised = advertised
    self.pairingInputs = pairingInputs
    self.onSecrets = onSecrets
    self.skipSas = skipSas
    session = SessionState(onFinished: onFinished)
  }

  var state: DeviceTransferState { session.value }

  func observeState() -> AsyncStream<DeviceTransferState> { session.observe() }

  /// How many connections are in a handshake now, for a test to wait on.
  var activeHandshakes: Int { guarded.withLockUnchecked { $0.active } }

  /// How many listeners are bound now, for a test to wait on.
  var listenerCount: Int { guarded.withLockUnchecked { $0.listeners.count } }

  // MARK: - Open

  /// Starts listening and returns the QR text.
  ///
  /// - Throws: `DeviceTransferException` (`noNetwork`) when there is nothing to listen on, and
  ///   `DeviceTransferUsageError.singleUse` when the session was opened before.
  func open() async throws -> String {
    let first = guarded.withLockUnchecked { guarded in
      defer { guarded.opened = true }
      return !guarded.opened
    }
    guard first else { throw DeviceTransferUsageError.singleUse }
    let secrets = PairingSecrets(pairingInputs)
    onSecrets(secrets)
    let qr: String
    do {
      let addresses = Array(
        await addressSource().filter(policy.allows)
          .reduce(into: [TransferAddress]()) { if !$0.contains($1) { $0.append($1) } }
          .prefix(TransferQrPayload.maxAddrs))
      if await access.status(for: addresses) == .denied {
        throw DeviceTransferException(.noNetwork)
      }
      let endpoints = await bindAll(addresses)
      // A `cancel()` that came while the address check and the binds were under way found no
      // listener to close: the ones bound since are closed here, not left up for the code's life.
      if session.value.isTerminal { throw DeviceTransferException(.cancelled) }
      if endpoints.isEmpty { throw DeviceTransferException(.noNetwork) }
      let payload = TransferQrPayload(
        addrs: Array(advertised(endpoints).prefix(TransferQrPayload.maxAddrs)),
        pk: secrets.keys.publicKey, sid: secrets.sid, psk: secrets.psk.copy(),
        expMillis: wallClock.currentTimeMillis &+ TransferQrPayload.ttlMillis)
      qr = payload.encode()
      payload.wipe()
    } catch let error as DeviceTransferException {
      closeListeners()
      secrets.wipe()
      fail(error.failure)
      throw error
    }
    let handshake = Handshake(qrBytes: Array(qr.utf8), psk: secrets.psk)
    guarded.withLockUnchecked { $0.handshake = handshake }
    session.advance(.listening(qr: qr))
    // A task that is cancelled before it starts still runs its body, which wipes `secrets` at its
    // end, where Kotlin's `launch` of a cancelled job never starts.
    let task = Task { await run(handshake: handshake, secrets: secrets) }
    guarded.withLockUnchecked { $0.runTask = task }
    // A `cancel()` between the check above and the task found no task to cancel
    if session.value.isTerminal {
      task.cancel()
      closeListeners()
      throw DeviceTransferException(.cancelled)
    }
    return qr
  }

  private func bindAll(_ addresses: [TransferAddress]) async -> [TransferEndpoint] {
    var endpoints: [TransferEndpoint] = []
    for address in addresses {
      let listener = await TransferListener.bind(address, clock: clock) { [weak self] connection in
        self?.accepted(connection) ?? connection.cancel()
      }
      guard let listener else { continue }
      guarded.withLockUnchecked { $0.listeners.append(listener) }
      endpoints.append(TransferEndpoint(address: address, port: listener.port))
    }
    return endpoints
  }

  // MARK: - Accepting

  /// A connection arrived: it is closed at once beyond the bounds, or before the QR exists, and
  /// otherwise handed to a handshake.
  private func accepted(_ connection: TransferConnection) {
    let handshake = guarded.withLockUnchecked { guarded -> Handshake? in
      guarded.attempts += 1
      if guarded.attempts > Self.maxAttempts { return nil }
      guarded.active += 1
      if guarded.active > Self.maxConcurrent {
        guarded.active -= 1
        return nil
      }
      guard let handshake = guarded.handshake else {
        guarded.active -= 1
        return nil
      }
      guarded.open[ObjectIdentifier(connection)] = connection
      return handshake
    }
    guard let handshake else {
      connection.cancel()
      return
    }
    Task { await runHandshake(connection, handshake) }
  }

  private func runHandshake(_ connection: TransferConnection, _ handshake: Handshake) async {
    var won = false
    do {
      let (pkNew, proof) = try await connection.withDeadline(handshakeWindow) {
        let pkNew = try await connection.readFrame(timeoutFailure: .timedOut)
        let proof = try await connection.readFrame(timeoutFailure: .timedOut)
        return (pkNew, proof)
      }
      if pkNew.count == PairingCrypto.keySize {
        let transcript = PairingCrypto.transcript(qrBytes: handshake.qrBytes, pkNew: pkNew)
        let valid = PairingCrypto.verifyProof(
          psk: handshake.psk, transcript: transcript, proof: proof)
        if valid { won = handshake.winner.complete(Pending(connection: connection, pkNew: pkNew)) }
      }
    } catch {
      // closed below
    }
    guarded.withLockUnchecked { guarded in
      guarded.active -= 1
      if !won { guarded.open[ObjectIdentifier(connection)] = nil }
    }
    if !won { connection.cancel() }
  }

  /// Waits for the first connection whose proof is valid. Each connection gets `handshake`; invalid
  /// ones are closed and listening goes on, within the attempt bounds.
  ///
  /// - Throws: `expired` when the code's window ends first, and `CancellationError`.
  private func acceptValid(_ handshake: Handshake) async throws -> Pending {
    let won: Pending?
    do {
      let winner = handshake.winner
      won = try await withTimeoutOrNil(ttl, clock: clock) { try await winner.value() }
    } catch {
      closeListeners()
      closeAttempts(except: nil)
      throw error
    }
    closeListeners()
    closeAttempts(except: won?.connection)
    guard let won else {
      handshake.winner.completedValue?.connection.cancel()
      throw DeviceTransferException(.expired)
    }
    return won
  }

  /// Everything but `keep` goes, which also frees the handshakes blocked on a read.
  private func closeAttempts(except keep: TransferConnection?) {
    let doomed = guarded.withLockUnchecked { guarded in
      let doomed = guarded.open.values.filter { $0 !== keep }
      guarded.open = [:]
      return Array(doomed)
    }
    for connection in doomed { connection.cancel() }
  }

  // MARK: - Pairing and the stream

  private func run(handshake: Handshake, secrets: PairingSecrets) async {
    var key: SecretBytes?
    var archiveKey: SecretBytes?
    do {
      let pending = try await acceptValid(handshake)
      let connection = pending.connection
      guarded.withLockUnchecked { $0.connection = connection }
      let built = PairingCrypto.transcript(qrBytes: handshake.qrBytes, pkNew: pending.pkNew)
      let derived: SecretBytes
      do {
        derived = try PairingCrypto.deriveSessionKey(
          ownPrivate: secrets.keys, peerPublic: pending.pkNew, sid: secrets.sid, transcript: built)
      } catch {
        throw DeviceTransferException(.authFailed)
      }
      key = derived
      let sas = PairingCrypto.sas(key: derived)
      let tag = PairingCrypto.confirmTag(key: derived)
      let archive = PairingCrypto.archiveKey(key: derived)
      archiveKey = archive
      let ack = PairingCrypto.ackKey(key: derived)
      guarded.withLockUnchecked { $0.ackKey = ack }
      derived.wipe()
      session.advance(.paired(sas: skipSas ? "" : sas))
      if skipSas { decision.complete(.confirmed) }
      switch try await awaitDecision(connection) {
      case .confirmed: break
      case .rejected: throw DeviceTransferException(.sasRejected)
      case .peerGone: throw DeviceTransferException(.peerClosed)
      }
      session.advance(.confirmed)
      try await connection.writeFrame(tag)
      let output = TrackedOutput(
        connection: connection, onBytes: { [session] in session.advanceStreaming($0) },
        onClosed: { [session] in session.setDone() },
        onError: { [weak self] _ in self?.fail(.io) })
      session.advance(.streaming(bytes: 0))
      guarded.withLockUnchecked { $0.handedOver = true }
      let copy = archive.copy()
      if !channel.complete(.success(TransferLink(key: copy, stream: output))) { copy.wipe() }
    } catch let error as DeviceTransferException {
      fail(error.failure)
    } catch is CancellationError {
      fail(.cancelled)
    } catch {
      fail(.io)
    }
    closeListeners()
    let handedOver = guarded.withLockUnchecked { $0.handedOver }
    if !handedOver {
      closeConnection()
      guarded.withLockUnchecked { guarded in
        guarded.ackKey?.wipe()
        guarded.ackKey = nil
      }
    }
    key?.wipe()
    archiveKey?.wipe()
    secrets.wipe()
  }

  /// Waits for the user's decision; meanwhile a closed connection (the new phone cancelled) or
  /// any byte from it ends the wait. The watcher only waits on the connection's reader, so the
  /// bytes it sees stay for the next reader.
  private func awaitDecision(_ connection: TransferConnection) async throws -> Decision {
    let decision = decision
    let watcher = Task {
      // The new phone sends nothing after its proof: data or the end both end the session.
      if await connection.reader.waitForActivity() { decision.complete(.peerGone) }
    }
    let decided: Decision?
    do {
      decided = try await withTimeoutOrNil(confirmWindow, clock: clock) {
        try await decision.value()
      }
    } catch {
      watcher.cancel()
      await watcher.value
      throw error
    }
    watcher.cancel()
    await watcher.value
    guard let decided else { throw DeviceTransferException(.expired) }
    return decided
  }

  // MARK: - The user's decision

  /// The user typed `typedDigits`, the six digits the new phone shows. True when they match (the
  /// session goes on). False when they do not, or when the state is not `paired` (an early call is
  /// ignored); the third wrong entry ends the session in `failed(.sasRejected)`.
  func confirmSas(_ typedDigits: String) -> Bool {
    guarded.withLockUnchecked { guarded in
      guard case .paired(let sas) = session.value else { return false }
      if decision.isCompleted { return false }
      if PairingCrypto.constantTimeEquals(Array(typedDigits.utf8), Array(sas.utf8)) {
        decision.complete(.confirmed)
        return true
      }
      guarded.wrongEntries += 1
      if guarded.wrongEntries >= Self.maxSasTries { decision.complete(.rejected) }
      return false
    }
  }

  /// The user says the six digits differ: `failed(.sasRejected)`. Ignored unless `paired`.
  func rejectSas() {
    guarded.withLockUnchecked { _ in
      if case .paired = session.value { decision.complete(.rejected) }
    }
  }

  /// Waits for the SAS and returns the link to write the archive to. The link's key is the archive
  /// key (never K); the caller wipes it and closes the stream when the archive is written.
  ///
  /// - Throws: `DeviceTransferException` when the session failed.
  func awaitChannel() async throws -> TransferLink<any ArchiveByteSink> {
    try await channel.value().get()
  }

  /// After the archive was written and the stream closed: waits up to `timeout` for the new
  /// phone's completion acknowledgement (sent by `TransferClient.sendImported()` once the import
  /// is committed) and returns true only for a valid one. The caller retires the old phone on
  /// true only. Ends the session either way.
  func awaitImported(timeout: Duration) async -> Bool {
    let taken = guarded.withLockUnchecked { guarded -> (TransferConnection, SecretBytes)? in
      guard guarded.handedOver, let connection = guarded.connection, let key = guarded.ackKey
      else { return nil }
      guarded.ackKey = nil
      return (connection, key)
    }
    guard let (connection, key) = taken else { return false }
    var valid = false
    do {
      let tag = try await connection.withDeadline(timeout) {
        try await connection.readFrame(timeoutFailure: .timedOut)
      }
      valid = PairingCrypto.constantTimeEquals(PairingCrypto.ackTag(ackKey: key), tag)
    } catch {
      valid = false
    }
    key.wipe()
    closeConnection()
    session.finish()
    return valid
  }

  /// Closes the listeners and the connection and ends the session in `failed(.cancelled)`.
  func cancel() {
    fail(.cancelled)
    guarded.withLockUnchecked { $0.runTask }?.cancel()
    closeListeners()
    closeConnection()
    session.finish()
  }

  // MARK: - Ending

  private func fail(_ reason: DeviceTransferFailure) {
    guard session.fail(reason) else { return }
    channel.complete(.failure(DeviceTransferException(reason)))
    decision.complete(.peerGone)
    session.finish()
  }

  private func closeListeners() {
    let listeners = guarded.withLockUnchecked { guarded in
      defer { guarded.listeners = [] }
      return guarded.listeners
    }
    for listener in listeners { listener.cancel() }
  }

  private func closeConnection() {
    guarded.withLockUnchecked { $0.connection }?.cancel()
  }
}
