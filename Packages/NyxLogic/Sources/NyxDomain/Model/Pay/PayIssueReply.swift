import Foundation
import NyxFoundation

/// The issuer's answer to `POST /v1/issue` (`docs/protocols/pay.md`, "Issue").
public enum PayIssueReply: Sendable, Equatable {
  /// The blind signatures, in the order of the request, and the first day the credential no longer
  /// covers ("YYYY-MM-DD") when the issuer said it.
  case issued(Data, paidThrough: String?)
  case notEntitled
  case tooEarly
  case alreadyIssued
  case badRequest
  case rateLimited
  case unavailable

  /// The reply of an HTTP `status` and `body`. A body or status the contract does not define is
  /// `unavailable`, which the engine tries again later.
  public init(status: Int, body: Data) {
    let fields = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any]
    if status == 200 {
      if let text = fields?["response"] as? String, let response = Base64Url.decode(text),
        !response.isEmpty
      {
        let day = (fields?["paid_through"] as? String).flatMap {
          SubscriptionDates.parse($0) == nil ? nil : $0
        }
        self = .issued(response, paidThrough: day)
      } else {
        self = .unavailable
      }
      return
    }
    switch (status, fields?["error"] as? String) {
    case (403, "not_entitled"): self = .notEntitled
    case (425, "too_early"): self = .tooEarly
    case (409, "already_issued"): self = .alreadyIssued
    case (400, "bad_request"): self = .badRequest
    case (429, "rate_limited"): self = .rateLimited
    default: self = .unavailable
    }
  }
}

/// What the engine does with an answer.
public enum PayIssueFollowUp: Sendable, Equatable {
  /// Unblind the response and keep the tokens.
  case keepTokens
  /// The subscription has lapsed: stop asking, set the flag for the banner, delete nothing.
  case lapse
  /// Ask again after this many seconds.
  case retry(afterSeconds: Int64)
  /// Drop the stored request of this epoch: it can never be answered.
  case forgetRequest
  /// The issuer cannot sign this month yet: keep the request, hold the epoch for a while, no lapse.
  case notYet
  /// Do not ask again before the next session.
  case wait

  /// How long a `rate_limited` answer is waited out.
  public static let rateLimitSeconds: Int64 = 60

  public static func of(_ reply: PayIssueReply) -> PayIssueFollowUp {
    switch reply {
    case .issued: .keepTokens
    case .notEntitled: .lapse
    case .rateLimited: .retry(afterSeconds: rateLimitSeconds)
    case .alreadyIssued, .badRequest: .forgetRequest
    case .tooEarly: .notYet
    case .unavailable: .wait
    }
  }
}
