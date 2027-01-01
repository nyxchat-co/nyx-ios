import Foundation
import Network
import NyxDomain
import NyxNetwork
import NyxTransferProtocol
import os

/// The transfer's own name for the protocol module's address; Network.framework has an
/// `IPv4Address` of its own.
typealias TransferAddress = NyxTransferProtocol.IPv4Address

/// One TCP connection of the transfer over Network.framework: the port of the `Socket` that
/// nyx-android's `TransferServer` and `TransferClient` hold.
///
/// Three differences from a socket shape this class:
///
/// - Half-close is `send(content: nil, contentContext: .finalMessage, isComplete: true)`, and
///   nothing else. Data goes on `.defaultStream` with `isComplete: false`: a send with
///   `isComplete: true` is a FIN too, and the new phone's acknowledgement still has to cross the
///   connection after the archive's end.
/// - Every receive goes through `reader`, the connection's one `ConnectionReader`.
/// - There is no `soTimeout`: a deadline is a `DeadlineTimer` that fails the reader with
///   `timedOut` and cancels the connection (`expire()`).
final class TransferConnection: @unchecked Sendable {
  /// Everything this connection receives.
  let reader: ConnectionReader

  private let connection: NWConnection
  private let clock: any Clock<Duration>
  private let ready = AsyncOneShot<Bool>()
  private let policyRefusal = OSAllocatedUnfairLock(initialState: false)
  private let peerRefusal = OSAllocatedUnfairLock(initialState: false)
  private let queue = DispatchQueue(label: "com.nyx.transfer.connection")

  /// Wraps `connection`, taken from a listener or dialled by `dial`.
  init(_ connection: NWConnection, clock: any Clock<Duration>) {
    self.connection = connection
    self.clock = clock
    reader = ConnectionReader { completion in
      connection.receive(minimumIncompleteLength: 1, maximumLength: ConnectionReader.chunkSize) {
        data, _, isComplete, error in
        completion(data, isComplete, error.map(TransferConnection.failure(of:)))
      }
    }
  }

  /// The connection to `endpoint`, not started.
  static func dial(
    _ endpoint: TransferEndpoint, clock: any Clock<Duration>,
    parameters: NWParameters = dialParameters()
  ) -> TransferConnection? {
    guard let port = NWEndpoint.Port(rawValue: endpoint.port),
      let host = Network.IPv4Address(Data(endpoint.address.octets))
    else { return nil }
    return TransferConnection(
      NWConnection(host: .ipv4(host), port: port, using: parameters), clock: clock)
  }

  /// The parameters of a dial: TCP that is kept off cellular and off `other` interfaces, which
  /// carry a VPN. The listener's addresses are the LAN's (`LocalAddresses` leaves those two out),
  /// and the same two are barred here, so a connection never goes out over mobile data or a
  /// tunnel to an address that is only the LAN's. Loopback is neither, so a test's dial passes.
  static func dialParameters() -> NWParameters {
    let parameters = tcp()
    parameters.prohibitedInterfaceTypes = [.cellular, .other]
    return parameters
  }

  /// TCP without Nagle's delay, as `Socket.tcpNoDelay` is on in nyx-android.
  static func tcp() -> NWParameters {
    let options = NWProtocolTCP.Options()
    options.noDelay = true
    return NWParameters(tls: nil, tcp: options)
  }

  // MARK: - Lifecycle

  /// Starts the connection. `awaitReady()` says when it is up.
  func start() {
    connection.stateUpdateHandler = { [self] state in
      switch state {
      case .ready:
        ready.complete(true)
      case .waiting(let error):
        // The connection retries in the background while it waits, which a dial must not do
        // for a refusal. An unreachable network is not an answer: the system reports it while
        // the Local Network question is still on screen, and the connect window ends the dial.
        switch Self.answer(toWaiting: error) {
        case .policyDenied:
          policyRefusal.withLock { $0 = true }
          ready.complete(false)
          reader.fail(.peerClosed)
        case .refused:
          peerRefusal.withLock { $0 = true }
          ready.complete(false)
          reader.fail(.peerClosed)
        case .retrying:
          break
        }
      case .failed(let error):
        if error.isLocalNetworkRefusal { policyRefusal.withLock { $0 = true } }
        if Self.answer(toWaiting: error) == .refused { peerRefusal.withLock { $0 = true } }
        ready.complete(false)
        reader.fail(Self.failure(of: error))
      case .cancelled:
        ready.complete(false)
        reader.fail(.peerClosed)
      default:
        break
      }
    }
    connection.start(queue: queue)
  }

  /// Waits until the connection is up.
  ///
  /// - Returns: false when it failed, was refused or cancelled, or the calling task is cancelled.
  func awaitReady() async -> Bool {
    (try? await ready.value()) ?? false
  }

  /// True when the connection ended because the system's local network policy refused it.
  var isPolicyDenied: Bool { policyRefusal.withLock { $0 } }

  /// True when the peer refused the connection: nothing listens at the address.
  var isRefused: Bool { peerRefusal.withLock { $0 } }

  /// Ends the connection and every read and write on it.
  func cancel() {
    reader.fail(.peerClosed)
    connection.cancel()
  }

  /// A deadline passed: ends the connection, and the reads on it report `timedOut`.
  func expire() {
    reader.fail(.timedOut)
    connection.cancel()
  }

  /// Runs `body` with a deadline of `duration` on the connection's clock: when it passes, the
  /// connection is cancelled and what `body` waits on ends with `timedOut`.
  func withDeadline<T>(_ duration: Duration, _ body: () async throws -> T) async rethrows -> T {
    let timer = DeadlineTimer(after: duration, clock: clock) { [self] in expire() }
    defer { timer.cancel() }
    return try await body()
  }

  // MARK: - Writing

  /// Hands `data` to the connection and returns once it is processed: the next write waits for
  /// the connection, which is the transfer's only flow control.
  func send(_ data: Data) async throws {
    try await withCheckedThrowingContinuation {
      (continuation: CheckedContinuation<Void, any Error>) in
      connection.send(
        content: data, contentContext: .defaultStream, isComplete: false,
        completion: .contentProcessed { error in
          if let error {
            continuation.resume(throwing: Self.failure(of: error))
          } else {
            continuation.resume()
          }
        })
    }
  }

  /// `send(_:)` for the archive stream's thread, which blocks until the data is processed.
  func sendBlocking(_ data: Data) throws {
    let outcome = Blocked()
    connection.send(
      content: data, contentContext: .defaultStream, isComplete: false,
      completion: .contentProcessed { error in
        outcome.finish(error.map(Self.failure(of:)))
      })
    try outcome.wait()
  }

  /// Ends the sending half: the peer reads the end of the stream, and this side still receives.
  func finish() async throws {
    try await withCheckedThrowingContinuation {
      (continuation: CheckedContinuation<Void, any Error>) in
      connection.send(
        content: nil, contentContext: .finalMessage, isComplete: true,
        completion: .contentProcessed { error in
          if let error {
            continuation.resume(throwing: Self.failure(of: error))
          } else {
            continuation.resume()
          }
        })
    }
  }

  /// `finish()` for the archive stream's thread.
  func finishBlocking() throws {
    let outcome = Blocked()
    connection.send(
      content: nil, contentContext: .finalMessage, isComplete: true,
      completion: .contentProcessed { error in
        outcome.finish(error.map(Self.failure(of:)))
      })
    try outcome.wait()
  }

  // MARK: - Frames

  /// Writes one handshake frame.
  ///
  /// - Throws: `DeviceTransferException`.
  func writeFrame(_ payload: [UInt8]) async throws {
    do {
      try await send(Data(TransferFraming.frame(payload)))
    } catch let failure as ConnectionFailure {
      throw DeviceTransferException(Self.transferFailure(failure, timeout: .timedOut))
    }
  }

  /// Reads one handshake frame of at most `maximum` bytes. The length is checked before the
  /// payload is waited for.
  ///
  /// - Throws: `DeviceTransferException`: `protocolViolation` for a bad length, `peerClosed` at
  ///   the end of the stream or a reset, `timeoutFailure` when a deadline of the connection
  ///   passed, `io` otherwise; `CancellationError` when the calling task is cancelled.
  func readFrame(
    maximum: Int = TransferFraming.maxHandshakeFrame, timeoutFailure: DeviceTransferFailure
  ) async throws -> [UInt8] {
    do {
      let header = try await reader.read(exactly: TransferFraming.headerSize)
      let length = try TransferFraming.payloadLength(header: header, maximum: maximum)
      return try await reader.read(exactly: length)
    } catch let failure as ConnectionFailure {
      throw DeviceTransferException(Self.transferFailure(failure, timeout: timeoutFailure))
    } catch let error as TransferFramingError {
      throw DeviceTransferException(error == .protocolViolation ? .protocolViolation : .peerClosed)
    }
  }

  // MARK: - Errors

  static func transferFailure(
    _ failure: ConnectionFailure, timeout: DeviceTransferFailure
  ) -> DeviceTransferFailure {
    switch failure {
    case .peerClosed: .peerClosed
    case .timedOut: timeout
    case .io: .io
    }
  }

  /// A reset, a broken pipe or a closed connection is the peer closing on us (Java's
  /// `SocketException`); any other error is `io`.
  static func failure(of error: NWError) -> ConnectionFailure {
    guard case .posix(let code) = error else { return .io }
    switch code {
    case .ECONNRESET, .EPIPE, .ECONNABORTED, .ENOTCONN, .ECANCELED, .EBADF, .ETIMEDOUT,
      .ECONNREFUSED:
      return .peerClosed
    default:
      return .io
    }
  }

  /// What a dial's `waiting` state says.
  enum WaitingAnswer: Equatable {
    /// The system's local network policy refused the connection.
    case policyDenied

    /// The peer refused it: nothing listens there.
    case refused

    /// The network may still carry it: the connection is retrying.
    case retrying
  }

  /// A refusal is a final answer for a dial. The errors of a network that is not reachable yet
  /// (`ENETDOWN`, `ENETUNREACH`, `EHOSTUNREACH`, `EHOSTDOWN`) are not: they show while the system
  /// asks the user for Local Network access, and the connection goes on when the answer is yes.
  static func answer(toWaiting error: NWError) -> WaitingAnswer {
    if error.isLocalNetworkRefusal { return .policyDenied }
    if case .posix(.ECONNREFUSED) = error { return .refused }
    return .retrying
  }
}

/// The outcome of a send, for the thread that blocks on it.
private final class Blocked: Sendable {
  private let signal = DispatchSemaphore(value: 0)
  private let outcome = OSAllocatedUnfairLock<ConnectionFailure?>(initialState: nil)

  func finish(_ failure: ConnectionFailure?) {
    outcome.withLock { $0 = failure }
    signal.signal()
  }

  func wait() throws {
    signal.wait()
    if let failure = outcome.withLock({ $0 }) { throw failure }
  }
}
