import NyxDomain
import NyxProtocol

extension WebSocketRepository {
  /// `sendRouted`, paying for the marks of `frame` once when the mediator asks for them
  /// (`payment_required`) and writing the same frame again: a refused forward was not published.
  /// `queued` are the others the same delivery is owed to: they are marked in that one request, as
  /// the mediator takes few requests a minute and no token for a DID that has its mark.
  ///
  /// - Throws: `PaymentRequiredError` when the wallet has no token for them, and what `sendRouted`
  ///   throws.
  func sendPaid(
    _ frame: RoutedFrame, with funding: (any PayFunding)?, queued: [String] = []
  ) async throws {
    do {
      try await sendRouted(frame)
    } catch let nacked as MediatorNackedError where nacked.code == .paymentRequired {
      guard let funding, !frame.payRequired.isEmpty else { throw nacked }
      let marks = queued.map { PayMark(did: $0, kind: .in) }
      // On the socket that refused it: a leave or a copy for a linked device has no row to look up
      switch await funding.fund(
        required: frame.payRequired, optional: frame.payOptional + marks, on: .main)
      {
      case .funded: try await sendRouted(frame)
      case .noToken: throw PaymentRequiredError()
      case .unavailable: throw nacked
      }
    }
  }

  /// `sendRoutedAndConfirm`, paying for the marks of `frame` as `sendPaid` does. A frame nothing
  /// pays for is answered with the mediator's NACK.
  func sendPaidAndConfirm(
    _ frame: RoutedFrame, timeoutMs: Int64, with funding: (any PayFunding)?
  ) async throws -> AckResult {
    let sent = try await sendRoutedAndConfirm(frame, timeoutMs: timeoutMs)
    guard case .nacked(.paymentRequired, _) = sent, let funding, !frame.payRequired.isEmpty,
      await funding.fund(required: frame.payRequired, optional: frame.payOptional, on: .main)
        == .funded
    else { return sent }
    return try await sendRoutedAndConfirm(frame, timeoutMs: timeoutMs)
  }
}
