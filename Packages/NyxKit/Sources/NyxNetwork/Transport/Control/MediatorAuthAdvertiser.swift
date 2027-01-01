import Foundation
import NyxDomain
import NyxFoundation
import NyxProtocol
import os

/// The one advertise writer (`docs/protocols/whistles.md`, "Transport: one socket over Tor per
/// whistle"; `docs/protocols/push.md`, "Advertise attributes and hints"): advertises one of our
/// DIDs to the mediator and waits for the answer that names it, one advertise per DID at a time.
///
/// Advertising is an AUTH message packed from the DID being advertised straight to the mediator
/// DID; the mediator answers with `body.ids = [<our AUTH id>]` and only then will it route
/// deliveries for that DID to this socket.
///
/// **Every advertise is live** (`docs/protocols/whistles.md`, "Transport: one socket over Tor per
/// whistle"): a control frame with `body.session` set to the connection's nonce, sent through
/// `MediatorControlClient` and answered by an ACK or a NACK. The mediator binds the DID on that
/// connection only when the nonce is the connection's, so a frame captured from one socket binds
/// nothing on another. On a connection whose session lists `push/1` it also carries the DID's
/// attributes, `class` and `wake`; on any other it is the binding alone, and a change
/// (`AdvertiseRequest.changed`) sends nothing, as it has no attribute to change. The call members
/// `call` and `call_auth`, and the wake type `ring`, belong to calls: they go out on a connection
/// whose session lists `call/2`, and `ring` only beside `call: true`.
///
/// **One writer per DID.** Advertises of one DID are serialised, each one held from the moment its
/// attributes are read until its answer, so the attributes are read when the advertise is written
/// (`ReceiveDidAttributesReading`) and the last advertise of a DID always carries the newest state:
/// two changes of one conversation, or a change and a re-advertise pass that started before it,
/// cannot leave the older attributes last. Advertises of different DIDs run side by side. The DIDs
/// are keyed on their code units, as Kotlin's map keys are.
///
/// **No push at the level** (`docs/protocols/push.md`, "Registration"): every `wake` goes out as
/// `[]`, read from the level when the advertise is written, and the class stays.
///
/// **NACKs.** A NACKed advertise had no effect, its `DIDS_MAP` binding included, and this writer
/// sends nothing again: the next pass, on the next connection, does. After `rate_limited`, and after
/// `unavailable` with `retry_after_s`, the writer also holds every further pass and change advertise
/// on that connection, so they wait for a later connection as the mediator asked. An advertise of a
/// DID coming into use (`AdvertiseRequest.opening`) still goes out: its flow cannot work without the
/// binding, and reports the refusal to its user.
///
/// **The wait is not optional.** A whistle DID that has not been ACKed has no reply path, so an
/// organisation that answers immediately would have its accept dropped before it reached the
/// mediator's routing table — and the source would sit on a `PENDING` conversation forever with
/// nothing to retry.
///
/// **A linked device** is bound and rung under its own device DIDs, and a chat, a mute or a leave
/// names the account's root, which it holds no key for. Whatever DID a caller names, the one this
/// device speaks as (`speakingAs`) is advertised.
///
/// The attribute reader is reached through `attributes`, called only when an advertise carries
/// attributes: it reads the database, and building this writer builds no database, as Android's
/// `dagger.Lazy` keeps it. A change advertised in the background runs in a task of its own, as
/// Android's `@WebSocketScope` launch does. No log line carries a DID.
public final class MediatorAuthAdvertiser: MediatorAdvertising {
  private let controlClient: MediatorControlClient
  private let ringAuthority: any CallRingAuthority
  private let attributes: @Sendable () -> any ReceiveDidAttributesReading
  private let pushAllowed: @Sendable () -> Bool?
  private let log: NyxLog

  /// One lock per DID, keyed on its UTF-8 bytes, kept only while an advertise of that DID holds or
  /// waits for it.
  private let locks = KeyedSerialExecutor<[UInt8]>()

  /// Whether `did` is a mailbox, which binds itself on its own socket and is never advertised on
  /// this one.
  private let isMailbox: @Sendable (String) async -> Bool

  /// The DID this device advertises where `did` is named.
  private let speakingAs: @Sendable (String) async -> String

  /// True from the start of the account delete until the wipe after it is done: no advertise is
  /// written, so none binds a DID after its `account-close` page.
  private let stopped = OSAllocatedUnfairLock(initialState: false)

  /// The account delete stops every advertise on this phone, or lets them go on again after a
  /// delete that failed; the wipe lets them go on for the next account.
  public func setStopped(_ value: Bool) {
    stopped.withLock { $0 = value }
  }

  /// The connection on which the mediator asked to wait (`holdsAfter`), or nil.
  private let heldConnection = OSAllocatedUnfairLock<Int?>(initialState: nil)

  /// A writer that sends the advertise control frame through `controlClient`, with the attributes
  /// of `attributes` and the push `pushAllowed` says the level has.
  public convenience init(
    controlClient: MediatorControlClient,
    ringAuthority: any CallRingAuthority,
    attributes: @escaping @Sendable () -> any ReceiveDidAttributesReading,
    pushAllowed: @escaping @Sendable () -> Bool?,
    isMailbox: @escaping @Sendable (String) async -> Bool = { _ in false },
    speakingAs: @escaping @Sendable (String) async -> String = { $0 }
  ) {
    self.init(
      controlClient: controlClient, ringAuthority: ringAuthority, attributes: attributes,
      pushAllowed: pushAllowed, log: NyxLog(.websocket), isMailbox: isMailbox,
      speakingAs: speakingAs)
  }

  init(
    controlClient: MediatorControlClient,
    ringAuthority: any CallRingAuthority,
    attributes: @escaping @Sendable () -> any ReceiveDidAttributesReading,
    pushAllowed: @escaping @Sendable () -> Bool?,
    log: NyxLog,
    isMailbox: @escaping @Sendable (String) async -> Bool = { _ in false },
    speakingAs: @escaping @Sendable (String) async -> String = { $0 }
  ) {
    self.isMailbox = isMailbox
    self.speakingAs = speakingAs
    self.controlClient = controlClient
    self.ringAuthority = ringAuthority
    self.attributes = attributes
    self.pushAllowed = pushAllowed
    self.log = log
  }

  /// Advertises `did` for `request`, waiting until the mediator answers or `timeout` elapses.
  /// Waits first for any advertise of the same DID still in hand.
  ///
  /// `timeout` defaults to `AppConstants.Mediator.authAckTimeout` (30 s). An advertise is an AUTH
  /// message (`docs/protocols/whistles.md`, "Transport: one socket over Tor per whistle"), so it
  /// reuses the connection AUTH's wait. The cold-Redis delay behind that budget applies to the
  /// first AUTH on a socket only; advertises keep the same 30 s so one AUTH wait covers every flow
  /// and a busy mediator gets the same slack on each. Callers use the default so every advertise
  /// shares it.
  ///
  /// - Parameter request: why `did` is advertised, which tells where its attributes come from.
  /// - Returns: `.success` when the mediator acknowledged this exact AUTH, and when there was
  ///   nothing to send: a change on a connection without `push/1`, or a DID the pass listed that
  ///   no longer receives. Every other outcome is an `.error`.
  /// - Throws: `CancellationError` when the calling task is cancelled, while it waits for its turn
  ///   or for the answer.
  public func advertise(
    _ did: String,
    request: AdvertiseRequest,
    timeout: Duration = AppConstants.Mediator.authAckTimeout
  ) async throws -> AppResult<Void> {
    let ours = await speakingAs(did)
    if await isMailbox(ours) { return .success(()) }
    return try await locks.run(Array(ours.utf8)) {
      try await advertiseLocked(ours, request: request, timeout: timeout)
    }
  }

  /// Advertises `did` after a change to the conversation it belongs to (`AdvertiseRequest.changed`),
  /// in a task of its own, and returns at once. Best effort: a failure is logged without the DID,
  /// and the next re-advertise pass, or the mediator's 30-day purge for a DID nothing receives on
  /// any more, covers it.
  public func advertiseLater(_ did: String) {
    if AndroidText.isBlank(did) { return }
    Task { [self] in
      try Task.checkCancellation()
      if case .error = try await advertise(did, request: .changed) {
        log.debug("The advertise of a changed DID did not go through")
      }
    }
  }

  /// `advertiseLater(_:)` for many DIDs, one after another: all at once they would hold up the
  /// messages sent on the same socket. After `rate_limited` the rest are held with every other
  /// change, for the next connection's pass.
  public func advertiseLater(inTurn dids: [String]) {
    if dids.isEmpty { return }
    Task { [self] in
      for did in dids {
        if case .error = try await advertise(did, request: .changed) {
          log.debug("The advertise of a changed DID did not go through")
        }
      }
    }
  }

  /// Whether an advertise written now carries attributes: the current connection's session lists
  /// `push/1`. With no connection, or on any other, an advertise is the binding alone and a change
  /// (`AdvertiseRequest.changed`) sends nothing.
  public func carriesAttributes() -> Bool {
    controlClient.lists(.push) || controlClient.lists(.call)
  }

  /// The number of advertises of `did` waiting for the one in hand, for the tests.
  func waiterCount(for did: String) -> Int {
    locks.waiterCount(for: Array(did.utf8))
  }

  /// The body of `advertise`. The caller holds the lock of `did`.
  private func advertiseLocked(
    _ did: String, request: AdvertiseRequest, timeout: Duration
  ) async throws -> AppResult<Void> {
    if stopped.withLock({ $0 }) {
      return .error(.networkError(message: "Advertising stopped: the account is being deleted"))
    }
    let connection = controlClient.connection
    let pushListed = connection?.lists(.push) == true
    let callListed = connection?.lists(.call) == true
    // `call` and `call_auth` do not depend on `push/1` (`docs/protocols/calls.md`, "Mediator
    // control plane")
    let withAttributes = pushListed || callListed
    // A change has nothing to advertise without attributes
    if request == .changed && !withAttributes { return .success(()) }
    // A level not read yet decides nothing: a change is not sent, and an opening one never says
    // push is on.
    let pushAnswer = pushAllowed()
    if request == .changed && pushListed && pushAnswer == nil { return .success(()) }
    guard let connection else { return .error(.networkError(message: "WebSocket not connected")) }
    if !request.isOpening, heldConnection.withLock({ $0 }) == connection.id {
      log.debug("Advertise held until a later connection, as the mediator asked")
      return .error(
        .networkError(message: "The mediator asked to wait for a later connection"))
    }

    var members = JSONObject()
    if withAttributes {
      let attrs: AdvertiseAttrs?
      do {
        attrs = try await attributes().attributesFor(did, request: request)
      } catch let cancellation as CancellationError {
        throw cancellation
      } catch {
        // Type only: a database error can quote the query and its arguments
        log.warning(
          "Could not read the attributes of a DID to advertise (\(errorTypeName(error)))")
        return .error(.databaseError(message: "Could not read the advertise attributes"))
      }
      guard let attrs else { return .success(()) }
      let verifier: Data?
      switch await callVerifier(of: did, attrs: attrs, callListed: callListed) {
      case .notCallable:
        verifier = nil
      case .verifier(let derived):
        verifier = derived
      case .naviaClosed:
        // Transient: `call: false` would unbind the mediator's verifier of a callable DID until
        // the next advertise, so nothing is sent and the next advertise retries.
        log.debug("An advertise waits for Navia to open")
        return .error(.networkError(message: "Navia is closed"))
      }
      members = attrs.members(
        backgroundDeliveryOn: pushListed && pushAnswer == true,
        callListed: callListed,
        callVerifier: verifier,
        pushListed: pushListed)
    }

    let result: ControlResult
    do {
      result = try await controlClient.request(
        MediatorPlaintext.typeAuth, requires: [], members: members, from: did,
        timeout: timeout)
    } catch let cancellation as CancellationError {
      throw cancellation
    } catch {
      // The DID stays out of the message: it is the identifier this whole feature exists to keep
      // unlinkable. The type only, as an error's description can carry it.
      log.error("Could not advertise a DID to the mediator (\(errorTypeName(error)))")
      return .error(.networkError(message: "Failed to send AUTH message"))
    }
    return outcome(of: result, connectionID: connection.id)
  }

  /// The verifier of the token that rings `did`, when `attrs` make it callable and Navia is open. A
  /// derivation that fails leaves the DID not callable, with the error's type only in the log; a
  /// closed Navia is its own answer, since the DID is callable once Navia opens.
  private func callVerifier(of did: String, attrs: AdvertiseAttrs, callListed: Bool) async
    -> CallVerifier
  {
    guard callListed else { return .notCallable }
    if let verifier = attrs.groupVerifier { return .verifier(verifier) }
    guard let peer = attrs.callPeer else { return .notCallable }
    do {
      guard let verifier = try await ringAuthority.ringVerifier(ownDid: did, peerDid: peer) else {
        return .naviaClosed
      }
      return .verifier(verifier)
    } catch {
      log.warning("Could not derive a call verifier (\(errorTypeName(error)))")
      return .notCallable
    }
  }

  private enum CallVerifier {
    case notCallable
    case verifier(Data)
    case naviaClosed
  }

  private func outcome(of result: ControlResult, connectionID: Int) -> AppResult<Void> {
    switch result {
    case .acked:
      return .success(())
    case .nacked(let code, let retryAfterSeconds):
      if Self.holdsAfter(code, retryAfterSeconds: retryAfterSeconds) {
        heldConnection.withLock { $0 = connectionID }
      }
      log.warning("The mediator refused an advertise (\(code.rawValue))")
      return .error(.networkError(message: "Advertise refused: \(code.rawValue)"))
    case .timedOut:
      return .error(.networkError(message: "Timeout waiting for server ACK"))
    case .connectionLost:
      return .error(.networkError(message: "Connection lost while waiting for server ACK"))
    case .notSent(let reason):
      return .error(.networkError(message: "Advertise not sent: \(reason.rawValue)"))
    case .replied:
      return .error(.networkError(message: "Unexpected reply to an advertise"))
    }
  }

  /// `rate_limited`, and `unavailable` with `retry_after_s`: the mediator asked for a wait, which
  /// this connection will not outlast.
  private static func holdsAfter(_ code: NackCode, retryAfterSeconds: Int64?) -> Bool {
    code == .rateLimited || (code == .unavailable && retryAfterSeconds != nil)
  }
}

extension AdvertiseRequest {
  /// Whether this is `opening`: a DID coming into use, which goes out even on a held connection.
  fileprivate var isOpening: Bool {
    if case .opening = self { return true }
    return false
  }
}
