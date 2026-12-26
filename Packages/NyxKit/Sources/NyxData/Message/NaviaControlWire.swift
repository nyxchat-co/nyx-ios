import NyxDomain
import NyxFoundation
import NyxNavia
import NyxProtocol

/// `ControlWire` over Navia and the socket: nyx-android's `NaviaControlWire`. The pack never opens
/// Navia again after a lock (`NaviaManager.packRoutedIfOpen`), seals through the ratchet as a chat
/// message does, and the send waits for the mediator's ACK (`WebSocketRepository.sendRouted`).
///
/// A NACK of a kind that repeating does not change ends the row (`WireResult.refused`); one that
/// asks to wait, or a connection that is not there, ends the pass (`WireResult.held`) without a
/// sleep on the server's `retry_after`, which would hold every other row behind it.
///
/// A frame the mediator refuses for want of a payment mark (`payment_required`) is paid for with a
/// token of the wallet and sent again once, with a new id. With no token the recipient's frames wait
/// (`WireResult.unpaid`) and the pass goes on; when funding could not be asked, the row is held for
/// the next pass. A frame is never dropped for either. With no token `onNeedsSubscription` is
/// called, so the app can open the paywall.
///
/// A frame from a whistle account goes on that whistle's own link (`WhistleWire`) and never on the
/// main socket; a link that is not up is `WireResult.held`, and the pass of the next link-up sends
/// it.
public final class NaviaControlWire: ControlWire {
  private let navia: any MessageNavia
  private let webSocketRepository: any WebSocketRepository
  private let whistleWire: any WhistleWire
  private let payFunding: (any PayFunding)?
  private let onNeedsSubscription: (@Sendable () -> Void)?
  private let followers: @Sendable () -> (any PeerFrameFollower)?
  private let log: NyxLog

  public convenience init(
    naviaManager: NaviaManager, webSocketRepository: any WebSocketRepository,
    whistleWire: any WhistleWire, payFunding: (any PayFunding)? = nil,
    onNeedsSubscription: (@Sendable () -> Void)? = nil,
    followers: @escaping @Sendable () -> (any PeerFrameFollower)? = { nil }
  ) {
    self.init(
      navia: naviaManager, webSocketRepository: webSocketRepository, whistleWire: whistleWire,
      payFunding: payFunding, onNeedsSubscription: onNeedsSubscription, followers: followers,
      log: NyxLog(.chat))
  }

  init(
    navia: any MessageNavia, webSocketRepository: any WebSocketRepository,
    whistleWire: any WhistleWire, payFunding: (any PayFunding)? = nil,
    onNeedsSubscription: (@Sendable () -> Void)? = nil,
    followers: @escaping @Sendable () -> (any PeerFrameFollower)? = { nil }, log: NyxLog
  ) {
    self.navia = navia
    self.webSocketRepository = webSocketRepository
    self.whistleWire = whistleWire
    self.payFunding = payFunding
    self.onNeedsSubscription = onNeedsSubscription
    self.followers = followers
    self.log = log
  }

  public func send(envelope: String, from: String, to: String) async throws -> WireResult {
    try await send(envelope: envelope, from: from, to: to, mayPay: true)
  }

  private func send(envelope: String, from: String, to: String, mayPay: Bool) async throws
    -> WireResult
  {
    let whistle: Bool
    do {
      whistle = try await whistleWire.carries(from)
    } catch is NaviaClosedError {
      return .held
    }
    if whistle { return try await sendFromWhistle(envelope, from, to) }
    let frame: RoutedFrame
    do {
      // A frame that is no message of the user asks no linked device for a session
      frame = try await NoDeviceInit.$active.withValue(true) {
        try await navia.packRoutedIfOpen(envelope, from: from, to: to)
      }
    } catch is CancellationError {
      throw CancellationError()
    } catch is RatchetNoSessionError {
      return .noSession
    } catch is NaviaClosedError {
      return .held
    } catch is ForeignMediatorError {
      // The recipient lives on another mediator: no later pack changes that
      return .refused
    } catch {
      log.warning("A control frame could not be packed: \(errorTypeName(error))")
      return .unconfirmed
    }

    do {
      try await webSocketRepository.sendRouted(frame)
      followers()?.frameWent(to: to)
      return .acked
    } catch is CancellationError {
      throw CancellationError()
    } catch let nacked as MediatorNackedError {
      guard nacked.code == .paymentRequired else { return Self.result(of: nacked.code) }
      // Refused although a token was just paid: the try counts, so that not every pass pays again
      guard mayPay else { return .unconfirmed }
      // The row stays for the next pass: no token now may be a token after the next batch, and
      // a frame is never dropped for want of one
      guard let payFunding, !frame.payRequired.isEmpty else { return .unpaid }
      switch await payFunding.fund(
        required: frame.payRequired, optional: frame.payOptional, on: .main)
      {
      case .funded: return try await send(envelope: envelope, from: from, to: to, mayPay: false)
      case .noToken:
        onNeedsSubscription?()
        return .unpaid
      case .unavailable: return .held
      }
    } catch is FrameTooLargeError {
      return .refused
    } catch is SendUnconfirmedError {
      return .unconfirmed
    } catch {
      // Not connected, or the socket refused the write: nothing was written
      log.warning("A control frame was not sent: \(errorTypeName(error))")
      return .held
    }
  }

  /// `send` from a whistle account: on its link, with the link's own answer.
  private func sendFromWhistle(_ envelope: String, _ from: String, _ to: String) async throws
    -> WireResult
  {
    do {
      switch try await whistleWire.send(
        whistleDid: from, to: to, envelope: envelope, openNavia: false)
      {
      case .acked:
        followers()?.frameWent(to: to)
        return .acked
      case .nacked(let code, _): return Self.result(of: code)
      case .timedOut, .unpaidAgain: return .unconfirmed
      case .notConnected, .failed: return .held
      }
    } catch is CancellationError {
      throw CancellationError()
    } catch is RatchetNoSessionError {
      return .noSession
    } catch is NaviaClosedError {
      return .held
    } catch is ForeignMediatorError {
      return .refused
    } catch {
      log.warning("A control frame of a whistle was not sent: \(errorTypeName(error))")
      return .unconfirmed
    }
  }

  private static func result(of code: NackCode) -> WireResult {
    switch code {
    case .invalid, .forbidden, .tooLarge, .gone, .notCallable: return .refused
    // The id was processed before: an earlier send of this frame did get through
    case .replayed: return .acked
    case .staleSession: return .unconfirmed
    case .paymentRequired: return .unpaid
    case .rateLimited, .updateRequired, .unavailable: return .held
    }
  }
}
