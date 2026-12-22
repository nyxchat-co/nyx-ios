import Foundation
import NyxDomain
import NyxFoundation
import NyxProtocol

/// The one client of the mediator's control plane (`docs/protocols/whistles.md`, "Transport: one
/// socket over Tor per whistle"; `docs/protocols/push.md`, "Registration" and step 6): the port of
/// nyx-android's `data/websocket/control/MediatorControlClient.kt`. The push registrar, the
/// advertise writer and attachments' blob control build on it; it sends nothing on
/// its own.
///
/// `request` sends one control frame and waits for its one answer: the mediator's ACK, or in its
/// place a content reply or a NACK. The frame goes out only on a connection whose session lists
/// every feature it needs, packed on an open Navia from the socket DID straight to the mediator DID
/// with `body.session` set to that connection's nonce, under a fresh UUID v4 id unless the caller
/// names one, and written on that connection only.
///
/// The answers are decoded by the socket manager's control stage, which hands them to the
/// `ControlCorrelator`.
///
/// A request that times out asks the socket manager to probe that connection
/// (`MediatorConnectionWriter.probeAfterControlTimeout(_:)`), so a half-open socket is redialled;
/// the answer to the caller is `ControlResult.timedOut` all the same.
///
/// The client waits for no connection, retries nothing, and reads neither `retry_after_s` nor the
/// session's usability: each feature client owns those. It runs the app lock's deadline check
/// itself before it uses a key (`LockDeadlineCheck`). Nothing here opens Navia, except an
/// unanswered frame packed for a send that opens it, and the nonce, the request ids, the DIDs and
/// the reply bodies stay out of every log line.
///
/// It reaches the socket manager through `writer`, called only for a write, so reading the
/// connection never builds the manager, as Android's `dagger.Lazy` keeps it.
public final class MediatorControlClient: Sendable {
  private static let fieldID = "id"

  private let correlator: ControlCorrelator
  private let writer: @Sendable () -> any MediatorConnectionWriter
  private let packer: any MediatorFramePacking
  private let mediatorDidRepository: any MediatorDidRepository
  private let lockDeadlineCheck: any LockDeadlineCheck
  private let mediatorDID: String
  private let clock: any Clock<Duration>
  private let newID: @Sendable () -> String
  private let log: NyxLog

  /// The client of `correlator`'s connection, writing through `writer`, packing with `packer` from
  /// the socket DID of `mediatorDidRepository` to `mediatorDID` (`MediatorEndpoint.mediatorDID`),
  /// behind `lockDeadlineCheck`, timing its waits on `clock`.
  public convenience init(
    correlator: ControlCorrelator,
    writer: @escaping @Sendable () -> any MediatorConnectionWriter,
    packer: any MediatorFramePacking,
    mediatorDidRepository: any MediatorDidRepository,
    lockDeadlineCheck: any LockDeadlineCheck,
    mediatorDID: String,
    clock: any Clock<Duration> = ContinuousClock()
  ) {
    self.init(
      correlator: correlator, writer: writer, packer: packer,
      mediatorDidRepository: mediatorDidRepository, lockDeadlineCheck: lockDeadlineCheck,
      mediatorDID: mediatorDID, clock: clock, newID: WireLimits.newID, log: NyxLog(.websocket)
    )
  }

  init(
    correlator: ControlCorrelator,
    writer: @escaping @Sendable () -> any MediatorConnectionWriter,
    packer: any MediatorFramePacking,
    mediatorDidRepository: any MediatorDidRepository,
    lockDeadlineCheck: any LockDeadlineCheck,
    mediatorDID: String,
    clock: any Clock<Duration>,
    newID: @escaping @Sendable () -> String,
    log: NyxLog
  ) {
    self.correlator = correlator
    self.writer = writer
    self.packer = packer
    self.mediatorDidRepository = mediatorDidRepository
    self.lockDeadlineCheck = lockDeadlineCheck
    self.mediatorDID = mediatorDID
    self.clock = clock
    self.newID = newID
    self.log = log
  }

  /// The authenticated connection and its session, or nil while there is none. A connection
  /// without a session, or without a feature, is a fact about that connection only; callers that
  /// judge across connections tell them apart by `MediatorConnection.id`.
  public var connection: MediatorConnection? { correlator.connection }

  /// `connection` and every change to it, the current one first.
  public func observeConnection() -> AsyncStream<MediatorConnection?> {
    correlator.observeConnection()
  }

  /// True when the current connection's session lists `feature`.
  public func lists(_ feature: MediatorFeature) -> Bool {
    correlator.connection?.lists(feature) == true
  }

  /// Sends one control frame of `type` on the current connection and waits for its answer.
  ///
  /// In order: the app lock's deadline check; the connection, its session and the `requires`
  /// features, with nothing packed or written when any is missing; the sender, `from` or else the
  /// socket DID; the plaintext, `{id, type, from, to: [mediator DID], body}` with `body` a copy of
  /// `members` and `session` set over it to the connection's nonce
  /// (`MediatorPlaintext.control(type:session:members:id:from:mediatorDID:)`); the pack on an open
  /// Navia; a check that the connection is still the one the frame was built for; the waiter,
  /// registered before the write; the write on that connection; and the wait.
  ///
  /// It returns a `ControlResult` for every failure. `.notSent` means nothing was written.
  ///
  /// - Parameters:
  ///   - requires: the features the frame's type needs; empty for a frame that needs only the
  ///     session, an advertise of a DID without attributes.
  ///   - members: the body's members other than `session`; left as they are.
  ///   - id: the frame's id: a fresh UUID v4 when nil, for a request whose every attempt gets its
  ///     own id; a caller that retries one frame passes the same id again.
  ///   - from: the DID the frame is packed from: the socket DID when nil; an advertise passes the
  ///     DID it advertises.
  ///   - timeout: how long to wait for the answer; a later answer matches nothing.
  /// - Throws: `CancellationError` when the calling task is cancelled, after which no waiter is
  ///   left behind. Nothing else.
  public func request(
    _ type: String,
    requires: Set<MediatorFeature>,
    members: JSONObject = JSONObject(),
    id: String? = nil,
    from: String? = nil,
    timeout: Duration = AppConstants.Mediator.controlReplyTimeout
  ) async throws -> ControlResult {
    if lockDeadlineCheck.lockIfDeadlinePassed() { return notSent(.sessionClosing) }
    guard let connection = correlator.connection else { return notSent(.notConnected) }
    guard let session = connection.session else { return notSent(.noSession) }
    guard requires.isSubset(of: session.features) else { return notSent(.featureNotListed) }

    let id = id ?? newID()
    // What a failure means, by how far the request has got
    var failure = ControlResult.Reason.noSocketDID
    let result: ControlResult
    do {
      var senderDID = from
      if senderDID == nil { senderDID = try await mediatorDidRepository.getOwnMediatorDid() }
      guard let sender = senderDID else { return notSent(.noSocketDID) }
      failure = .packFailed
      guard
        let packed = try await pack(
          type, session: session, members: members, id: id, from: sender)
      else {
        result = .notSent(.naviaClosed)
        log.debug("Control request \(Self.shortName(of: type)): \(result)")
        return result
      }
      if correlator.connection?.id != connection.id { return notSent(.connectionChanged) }
      failure = .socketRefused
      result = try await sendAndAwait(
        connectionID: connection.id, id: id, frame: packed, timeout: timeout)
    } catch is CancellationError {
      throw CancellationError()
    } catch is FrameTooLargeError {
      // Reported by the write, in one line with the two sizes
      result = .notSent(.frameTooLarge)
    } catch {
      // The type only: an error can quote its input, a DID or the plaintext among it
      log.warning("Control request failed before the write (\(errorTypeName(error)))")
      result = .notSent(failure)
    }
    log.debug("Control request \(Self.shortName(of: type)): \(result)")
    return result
  }

  /// The first half of `request`: the plaintext of a control frame `id` of `type` from `from` to
  /// the mediator DID, with `body` a copy of `members` and `session` set to the nonce of
  /// `session`, packed on the Navia that is open.
  ///
  /// - Returns: the packed frame, or nil when Navia is closed.
  /// - Throws: `MediatorControlError.unwritableMembers` when org.json cannot write `members`, and
  ///   what the pack throws.
  private func pack(
    _ type: String,
    session: MediatorSession,
    members: JSONObject,
    id: String,
    from: String
  ) async throws -> String? {
    guard
      let plaintext = MediatorPlaintext.control(
        type: type, session: session.nonce, members: members, id: id, from: from,
        mediatorDID: mediatorDID)
    else { throw MediatorControlError.unwritableMembers }
    switch try await packer.packDirect(
      plaintext, from: from, to: mediatorDID, openNavia: false)
    {
    case .packed(let frame): return frame
    case .naviaClosed: return nil
    }
  }

  /// The second half of `request`: registers the waiter of `id` on the connection
  /// `connectionID`, writes `frame` on that connection and waits up to `timeout` for the answer.
  /// The waiter is dropped on the way out, so a late answer matches nothing.
  private func sendAndAwait(
    connectionID: Int,
    id: String,
    frame: String,
    timeout: Duration
  ) async throws -> ControlResult {
    guard let waiter = correlator.register(connectionID: connectionID, id: id) else {
      return .notSent(.idInUse)
    }
    defer { correlator.unregister(id, waiter) }
    guard try await writer().sendOnConnection(connectionID, frame: frame) else {
      let gone = correlator.connection?.id != connectionID
      return .notSent(gone ? .connectionChanged : .socketRefused)
    }
    let answer = try await withTimeoutOrNil(timeout, clock: clock) {
      try await waiter.value()
    }
    if let answer { return answer }
    // A frame written and not answered may mean a socket that no longer carries frames
    writer().probeAfterControlTimeout(connectionID)
    return .timedOut
  }

  private func notSent(_ reason: ControlResult.Reason) -> ControlResult {
    let result = ControlResult.notSent(reason)
    log.debug("Control request: \(result)")
    return result
  }

  /// The last path segment of a type URI: `push-register` of
  /// `https://didcomm.org/navia/1.0/push-register`, as Kotlin's `substringAfterLast('/')`.
  static func shortName(of type: String) -> String {
    guard let slash = type.lastIndex(of: "/") else { return type }
    return String(type[type.index(after: slash)...])
  }
}

/// A control request the client refuses before it reads anything.
public enum MediatorControlError: Error, Sendable, Equatable {
  /// org.json cannot write the members (a NaN or an infinity in an array), which the request
  /// reports as a failed pack, as Android's `JSONObject.toString` failing does.
  case unwritableMembers
}
