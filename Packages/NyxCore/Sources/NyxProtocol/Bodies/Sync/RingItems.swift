import Foundation
import NyxFoundation

/// The `ring` item: `{"t":"ring","callee":<device DID>,"token":<base64url>}`, the token that rings
/// one DID of a contact (`call_token(own root, callee)`), which only the main device can derive.
public struct RingGift: Sendable, Equatable, CustomStringConvertible {
  public let callee: String
  public let token: Data

  public init(callee: String, token: Data) {
    self.callee = callee
    self.token = token
  }

  public var description: String { "RingGift([REDACTED])" }
}

public enum RingItems {
  private static let tokenBytes = 32

  public static func item(_ gift: RingGift) -> SyncItem {
    var body = JSONObject()
    body.put("callee", gift.callee)
    body.put("token", Base64Url.encode(gift.token))
    return .linking(.ring, body)
  }

  public static func parse(_ body: JSONObject) -> RingGift? {
    guard let callee = body.optNonEmptyString("callee"), callee.hasPrefix("did:"),
      let token = Base64Url.decode(body.optString("token")), token.count == tokenBytes
    else { return nil }
    return RingGift(callee: callee, token: token)
  }
}
