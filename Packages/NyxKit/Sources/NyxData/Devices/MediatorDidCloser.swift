import Foundation
import NyxDomain
import NyxFoundation
import NyxProtocol

/// `navia/1.0/did-close` (navia's `docs/protocol.md`, 5.15), on the main connection or on one
/// mailbox's own link, and only where `close/1` is listed: nyx-android's `MediatorDidCloser`.
public struct MediatorDidCloser: DidCloser {
  static let type = "https://didcomm.org/navia/1.0/did-close"
  /// The mediator takes up to 20 s over a full frame; an answer given up on leaves the frame's size
  /// as it is.
  static let replyTimeout = Duration.seconds(25)

  /// One control request and its answer.
  public typealias Request =
    @Sendable (
      _ type: String, _ requires: Set<MediatorFeature>, _ members: JSONObject, _ timeout: Duration
    ) async throws -> ControlResult

  private let main: Request
  private let mailbox: @Sendable (String) -> Request

  /// `main` asks on the main connection, `mailbox` on the link of one of our mailboxes.
  public init(main: @escaping Request, mailbox: @escaping @Sendable (String) -> Request) {
    self.main = main
    self.mailbox = mailbox
  }

  public func close(_ closings: [Data], mailbox did: String?) async throws -> CloseAnswer {
    var array = JSONArray()
    for closing in closings { array.put(Base64Url.encode(closing)) }
    var members = JSONObject()
    members.put("closings", array)
    let request = did.map(mailbox) ?? main
    let result = try await request(Self.type, [.close], members, Self.replyTimeout)
    return Self.answer(of: result, sent: closings.count)
  }

  static func answer(of result: ControlResult, sent: Int) -> CloseAnswer {
    switch result {
    case .replied(_, let body):
      return results(of: body, sent: sent)
    case .nacked(.rateLimited, let retryAfter):
      return .rateLimited(retryAfterSeconds: retryAfter)
    case .nacked(.unavailable, let retryAfter):
      return .unavailable(retryAfterSeconds: retryAfter)
    default:
      return .notTaken
    }
  }

  /// The `did-closed` body; a result this app does not know leaves its closing owed.
  private static func results(of body: String, sent: Int) -> CloseAnswer {
    guard let json = try? JSONObject(parsing: body), let results = json.optJSONArray("results"),
      results.count == sent
    else { return .notTaken }
    let each = (0..<sent).map { index -> CloseResult in
      switch results.optString(index) {
      case "ok": .ok
      case "invalid": .invalid
      default: .later
      }
    }
    let retryAfter = json.optLong("retry_after_s", fallback: 0)
    return .answered(each, retryAfterSeconds: retryAfter > 0 ? retryAfter : nil)
  }
}
