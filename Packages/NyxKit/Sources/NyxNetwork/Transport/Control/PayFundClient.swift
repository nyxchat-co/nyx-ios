import NyxDomain
import NyxFoundation
import NyxNavia
import NyxProtocol

/// The `fund` control frame of the payment tokens (`docs/protocols/pay.md`, "Fund"): it sends the
/// items over `MediatorControlClient` and reads the `funded` reply. Which DIDs to fund, with which
/// token, and what the wallet does with the answer is the caller's.
///
/// Neither a token nor a DID is logged.
public struct PayFundClient: Sendable {
  /// What came of one `fund` frame.
  public enum Reply: Sendable, Equatable {
    /// One word for each item, in order.
    case answers([PayFundCodec.Answer])
    /// The frame was written and no answer came, or the connection ended first. An item may have
    /// taken effect: the same frame sent again finds it `spent`.
    case unanswered
    /// The account sent too many `fund` frames this minute.
    case rateLimited
    /// The mediator did not take the frame: it does not serve `pay/1` on this connection, the
    /// frame was refused, or nothing could be written.
    case unavailable
  }

  private let request: @Sendable (JSONObject) async throws -> ControlResult
  private let listed: @Sendable () -> Bool
  private let log: NyxLog

  public init(controlClient: MediatorControlClient, log: NyxLog = NyxLog(.websocket)) {
    request = { members in
      try await controlClient.request(PayFundCodec.typeFund, requires: [.pay], members: members)
    }
    listed = { controlClient.lists(.pay) }
    self.log = log
  }

  /// The client of one mailbox: the frame goes on that mailbox's own socket and no other.
  public init(
    mailboxDid: String, control: any WhistleControl, timeout: Duration,
    log: NyxLog = NyxLog(.websocket)
  ) {
    request = { members in
      try await control.request(
        whistleDid: mailboxDid, type: PayFundCodec.typeFund, requires: [.pay], members: members,
        timeout: timeout
      ).result
    }
    listed = { true }
    self.log = log
  }

  /// Whether the connection that is up lists `pay/1`.
  public var isListed: Bool { listed() }

  /// Sends `items`, at most `PayFundCodec.maxItems`, as one frame.
  public func fund(_ items: [PayFundCodec.Item]) async throws -> Reply {
    guard let members = PayFundCodec.members(items: items) else { return .unavailable }
    let result = try await request(members)
    guard case .replied(let type, let body) = result, type == PayFundCodec.typeFunded else {
      let err = if case .nacked(let code, _) = result { 1 + Diag.nack(code) } else { 0 }
      Diag.event(.payFund, (.outcome, 1), (.err, err))
      switch result {
      case .nacked(.rateLimited, _): return .rateLimited
      case .timedOut, .connectionLost: return .unanswered
      default:
        log.debug("Fund not taken: \(result)")
        return .unavailable
      }
    }
    guard let answers = PayFundCodec.answers(of: body, count: items.count) else {
      Diag.event(.payFund, (.outcome, 2), (.err, 0))
      return .unavailable
    }
    return .answers(answers)
  }
}
