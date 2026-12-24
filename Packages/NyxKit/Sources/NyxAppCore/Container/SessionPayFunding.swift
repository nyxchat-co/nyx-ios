import NyxDomain
import NyxPay

/// The wallet's funder, reached through the session when a ring needs it: the call signaling is
/// the app's, the wallet is the session's.
struct SessionPayFunding: PayFunding {
  let funder: @Sendable () -> PayFunder

  func fund(required: [PayMark], optional: [PayMark]) async -> PayFundResult {
    await funder().fund(required: required, optional: optional)
  }

  func fund(required: [PayMark], optional: [PayMark], on socket: MarkSocket) async
    -> PayFundResult
  {
    await funder().fund(required: required, optional: optional, on: socket)
  }

  func fundIfMissing(_ marks: [PayMark]) async -> PayFundResult {
    await funder().fundIfMissing(marks)
  }

  func fundIfMissing(_ marks: [PayMark], on socket: MarkSocket) async -> PayFundResult {
    await funder().fundIfMissing(marks, on: socket)
  }
}
