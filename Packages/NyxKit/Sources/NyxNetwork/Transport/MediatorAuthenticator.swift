import Foundation
import NyxDomain
import NyxFoundation
import NyxProtocol

/// The AUTH that opens a mediator connection, from the socket DID (`docs/protocols/whistles.md`,
/// "Transport: one socket over Tor per whistle", "The connection's handshake"): the part of
/// nyx-android's `WebSocketManager` that plans it before a dial (`performConnection`) and, once the
/// socket is open, waits for the mediator's hello, packs the AUTH that echoes the hello's challenge
/// and waits for its ACK (`authenticate`). The socket manager runs it on every connection; the
/// connection counts as usable only once the ACK lands, as the mediator drops anything else before
/// it has stored the socket DID.
///
/// The challenge belongs to the socket that received it, so the AUTH is packed after the hello and
/// never before the dial: a redial of the same DID packs its own, and a captured AUTH names a
/// challenge no other socket has.
///
/// It owns neither the socket nor the connection state: the socket manager decides what a
/// superseded connection does, publishes the session of the AUTH ACK to the `ControlCorrelator`,
/// and redials after `ReconnectBackoff`.
public struct MediatorAuthenticator: Sendable {
  /// What the AUTH of one dial attempt is built from, before the mediator's hello has named its
  /// challenge.
  public struct AuthPlan: Sendable, Equatable, CustomStringConvertible, CustomReflectable {
    /// The AUTH's id, a fresh UUID v4 per attempt, which its ACK names.
    public let id: String

    /// The socket DID the AUTH is packed from.
    public let did: String

    /// The install's device epoch, or nil when it never restored an archive.
    public let deviceEpoch: Int64?

    public init(id: String, did: String, deviceEpoch: Int64?) {
      self.id = id
      self.did = did
      self.deviceEpoch = deviceEpoch
    }

    /// Neither the id nor the DID.
    public var description: String { "AuthPlan" }

    public var customMirror: Mirror {
      Mirror(self, children: ["description": description], displayStyle: .struct)
    }
  }

  /// What `prepare()` leaves the dial loop with.
  public enum Preparation: Sendable, Equatable {
    /// The plan of the AUTH to build once the socket's hello arrives: dial.
    case ready(AuthPlan)

    /// The app lock's deadline has passed and the session is closing, which wants no connection:
    /// stop dialling. The session's close disconnects.
    case abandoned

    /// No socket DID, or the device epoch cannot be read: try again after the backoff.
    case retry
  }

  private let packer: any MediatorFramePacking
  private let lockDeadlineCheck: any LockDeadlineCheck
  private let socketDID: @Sendable () async -> String?
  private let deviceEpoch: @Sendable () throws -> Int64?
  private let mediatorDID: String
  private let platform: String
  private let build: Int64
  private let clock: any Clock<Duration>
  private let newID: @Sendable () -> String
  private let log: NyxLog

  /// The AUTH from the DID `socketDID` returns (the socket manager's, which generates and stores
  /// it on first use, or nil when it cannot) to `mediatorDID`, packed with `packer` behind
  /// `lockDeadlineCheck`, its waits timed on `clock`. `deviceEpoch` is read when each AUTH is
  /// planned, and goes into the AUTH body only when it answers a value: it never makes one up.
  /// `platform` and `build` are the `client` record of the AUTH, which the mediator holds against
  /// its `min_client`.
  public init(
    packer: any MediatorFramePacking,
    lockDeadlineCheck: any LockDeadlineCheck,
    socketDID: @escaping @Sendable () async -> String?,
    deviceEpoch: @escaping @Sendable () throws -> Int64? = { nil },
    mediatorDID: String,
    platform: String = MediatorPlaintext.clientPlatform,
    build: Int64,
    clock: any Clock<Duration> = ContinuousClock()
  ) {
    self.init(
      packer: packer, lockDeadlineCheck: lockDeadlineCheck, socketDID: socketDID,
      deviceEpoch: deviceEpoch, mediatorDID: mediatorDID, platform: platform, build: build,
      clock: clock, newID: WireLimits.newID, log: NyxLog(.websocket))
  }

  init(
    packer: any MediatorFramePacking,
    lockDeadlineCheck: any LockDeadlineCheck,
    socketDID: @escaping @Sendable () async -> String?,
    deviceEpoch: @escaping @Sendable () throws -> Int64? = { nil },
    mediatorDID: String,
    platform: String = MediatorPlaintext.clientPlatform,
    build: Int64,
    clock: any Clock<Duration>,
    newID: @escaping @Sendable () -> String,
    log: NyxLog
  ) {
    self.packer = packer
    self.lockDeadlineCheck = lockDeadlineCheck
    self.socketDID = socketDID
    self.deviceEpoch = deviceEpoch
    self.mediatorDID = mediatorDID
    self.platform = platform
    self.build = build
    self.clock = clock
    self.newID = newID
    self.log = log
  }

  /// Plans the AUTH of one dial attempt.
  ///
  /// In order: the app lock's deadline check, right before the attempt and before the socket DID
  /// can use a key; the socket DID; the device epoch, when the install has one; and a fresh id,
  /// never reused across attempts, as an ACK waiter keyed by a reused id would let one ACK mark
  /// two sockets authenticated. Nothing is packed: the AUTH needs the challenge of the socket's
  /// hello (`authenticate(_:on:hello:acks:isCurrent:)`).
  ///
  /// An epoch that cannot be read is `.retry`, not an AUTH without it: that AUTH would present an
  /// install that restored as one that never did.
  ///
  /// - Throws: `CancellationError` when the calling task is cancelled. Nothing else.
  public func prepare() async throws -> Preparation {
    if lockDeadlineCheck.lockIfDeadlinePassed() {
      log.info("Session locked - dial abandoned")
      return .abandoned
    }
    guard let did = await socketDID(), !did.isEmpty else {
      // Retry rather than giving up: without it the app sits disconnected until the next
      // auth-state change, which for a logged-in user may never come.
      log.error("Failed to get DID for mediator - will retry")
      return .retry
    }
    try Task.checkCancellation()
    let epoch: Int64?
    do {
      epoch = try deviceEpoch()
    } catch {
      // The type only: the error can quote the preferences it read
      log.error("Error reading the device epoch (\(errorTypeName(error)))")
      return .retry
    }
    return .ready(AuthPlan(id: newID(), did: did, deviceEpoch: epoch))
  }

  /// Waits up to `helloTimeout` for the mediator's hello on `hello`, packs the AUTH that echoes its
  /// challenge as one direct frame, writes it on `socket` and waits up to `timeout` for the
  /// mediator to ACK its id, through `acks`: Android's `authenticate`, `awaitHelloAndSendAuth` and
  /// `sendAndAwaitAckInternal`.
  ///
  /// The wait for the hello can span a redial or a disconnect, and the lock deadline can pass in
  /// it: `isCurrent` is asked once the hello is in, and a connection that is no longer the current
  /// one, or whose session is closing after a lock, packs no AUTH. The waiter is registered before
  /// the write, as the ACK can land before the write returns, and dropped on the way out. The
  /// frame goes through the frame budget (`FrameBudget.check`).
  ///
  /// `onionProof` is given on the onion route: it answers the counter of the proof of work for the
  /// challenge, and the AUTH then names the main account and carries it
  /// (`MediatorPlaintext.connectionAuth`). It runs after the lock deadline check and before the
  /// pack, and the check is made again after it, as the search takes seconds; no counter is a
  /// failed AUTH.
  ///
  /// `onAuthSending` is called right before the AUTH is written: what the mediator answers it with
  /// can arrive before the write returns.
  ///
  /// - Returns: `.acked`; `.timedOut` when no hello or no ACK came in time; `.notConnected` when
  ///   the connection was replaced or locked meanwhile, or the socket refused the frame (closing,
  ///   or its queue full); `.failed` when the AUTH could not be packed, the socket dropped while
  ///   waiting (`AckWait.failed`) or the frame is over the budget; `.nacked` when the mediator
  ///   refused it.
  /// - Throws: `CancellationError` when the calling task is cancelled.
  public func authenticate(
    _ plan: AuthPlan,
    on socket: any WebSocketTransport,
    hello: AsyncOneShot<String>,
    acks: any MediatorAckWaiting,
    isCurrent: @Sendable () -> Bool,
    helloTimeout: Duration = AppConstants.Mediator.helloTimeout,
    timeout: Duration = AppConstants.Mediator.authAckTimeout,
    onionProof: (@Sendable (_ challenge: String) async -> UInt64?)? = nil,
    onAuthSending: @Sendable () -> Void = {}
  ) async throws -> AckResult {
    guard
      let challenge = try await withTimeoutOrNil(
        helloTimeout, clock: clock, operation: { try await hello.value() })
    else {
      log.error("No hello from the mediator - the connection is dropped")
      return .timedOut
    }
    if !isCurrent() || lockDeadlineCheck.lockIfDeadlinePassed() { return .notConnected }
    var counter: UInt64?
    if let onionProof {
      guard let solved = await onionProof(challenge) else {
        return .failed(reason: "No proof of work for the onion AUTH")
      }
      // The search took seconds: the connection or the lock may have moved meanwhile
      if !isCurrent() || lockDeadlineCheck.lockIfDeadlinePassed() { return .notConnected }
      counter = solved
    }
    let plaintext = MediatorPlaintext.connectionAuth(
      id: plan.id, from: plan.did, mediatorDID: mediatorDID, challenge: challenge,
      platform: platform, build: build, deviceEpoch: plan.deviceEpoch, onionProof: counter)
    let packed: String
    do {
      switch try await packer.packDirect(
        plaintext, from: plan.did, to: mediatorDID, openNavia: true)
      {
      case .packed(let frame): packed = frame
      case .naviaClosed:
        log.error("AUTH could not be packed (Navia closed)")
        return .failed(reason: "AUTH could not be packed")
      }
    } catch is CancellationError {
      throw CancellationError()
    } catch {
      // The type only: an error can quote its input, a DID or the plaintext among it
      log.error("AUTH could not be packed (\(errorTypeName(error)))")
      return .failed(reason: "AUTH could not be packed")
    }
    log.info("Auth message prepared, length: \(packed.utf16.count) chars - sending AUTH")

    let waiter = acks.register(plan.id)
    defer { acks.unregister(plan.id) }
    do {
      try FrameBudget.check(packed)
    } catch {
      return .failed(reason: error.message)
    }
    onAuthSending()
    guard socket.send(packed) else {
      log.warning("Socket refused the AUTH (closing or queue full)")
      return .notConnected
    }
    let answer = try await withTimeoutOrNil(timeout, clock: clock) { try await waiter.value() }
    let result: AckResult
    switch answer {
    case .acked: result = .acked
    case .nacked(let code, let retryAfterSeconds, _):
      result = .nacked(code: code, retryAfterSeconds: retryAfterSeconds)
    case .failed(let reason): result = .failed(reason: reason)
    case nil: result = .timedOut
    }
    if result == .acked {
      log.info("WebSocket authenticated")
    } else {
      log.error("WebSocket AUTH failed (\(Self.caseName(of: result)))")
    }
    return result
  }

  /// The case of `result`, never a reason's text.
  static func caseName(of result: AckResult) -> String {
    switch result {
    case .acked: "Acked"
    case .nacked: "Nacked"
    case .unpaidAgain: "UnpaidAgain"
    case .timedOut: "TimedOut"
    case .notConnected: "NotConnected"
    case .failed: "Failed"
    }
  }
}

/// The ACK waiters the AUTH registers with: nyx-android's `AckTracker`, which the socket manager
/// owns and completes from the mediator's direct ACKs.
public protocol MediatorAckWaiting: Sendable {
  /// A waiter for the message `id`, registered before the message is written. Registering an id
  /// twice gives the same waiter.
  func register(_ id: String) -> AsyncOneShot<AckWait>

  /// Drops the waiter for `id` without completing it.
  func unregister(_ id: String)
}

/// How an ACK waiter ends.
public enum AckWait: Sendable, Equatable {
  /// The mediator ACKed the message.
  case acked

  /// The mediator refused the message with a NACK: the code, the `retry_after_s` it carried, and
  /// whether it says the DID forwarded to is closed.
  case nacked(code: NackCode, retryAfterSeconds: Int64?, closed: Bool = false)

  /// The socket dropped while the message waited, for `reason`: what `AckTracker.failAll` fails
  /// its waiters with.
  case failed(reason: String)
}

/// The wait between two dial attempts.
///
/// The n-th wait since the last reset is `AppConstants.WebSocket.baseReconnectDelay` × 2ⁿ, with
/// n counted from 0 and held at 10, and capped at `AppConstants.WebSocket.maxReconnectDelay`: 1 s,
/// 2 s, 4 s, 8 s, 16 s, then 30 s. Each wait is then spread 25 % either way, so phones that lost
/// the same mediator at the same moment do not all dial again together. A connection that
/// authenticates resets it, as does a dial the app starts at once (a network change, the app
/// coming to the foreground).
public struct ReconnectBackoff: Sendable, Equatable {
  /// The waits taken since the last reset, wrapping as Kotlin's `Int` does.
  public private(set) var attempts: Int32 = 0

  public init() {}

  /// A backoff that has taken `attempts` waits.
  init(attempts: Int32) {
    self.attempts = attempts
  }

  /// How far a wait is spread either way: a quarter of itself.
  static let jitter = 0.25

  /// The next wait, which counts as taken.
  ///
  /// - Parameter random: a number in [0, 1) that places the wait inside its spread: 0.5 leaves it
  ///   as it is, 0 takes the quarter off and 1 would add it.
  public mutating func nextDelay(random: Double = .random(in: 0..<1)) -> Duration {
    // Kotlin's `1 shl n` reads the low five bits of n
    let shift = Int64(min(attempts, 10) & 31)
    let base = AppConstants.WebSocket.baseReconnectDelay
    let maximum = AppConstants.WebSocket.maxReconnectDelay
    attempts &+= 1
    let delay = base * Int64(Int32(1) << Int32(shift))
    return min(delay, maximum) * (1 + (random * 2 - 1) * Self.jitter)
  }

  /// Starts over from the first wait.
  public mutating func reset() {
    attempts = 0
  }
}
