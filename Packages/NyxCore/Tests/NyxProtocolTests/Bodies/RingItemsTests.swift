import Foundation
import NyxFoundation
import Testing

@testable import NyxProtocol

/// The `ring` item the main device gives its linked devices (navia's `docs/protocol.md`, 7.7).
struct RingItemsTests {
  private func body(_ item: SyncItem) -> JSONObject {
    guard case .linking(_, let body) = item else { return JSONObject() }
    return body
  }

  @Test("a ring item carries one callee and a 32-byte token, and nothing else is read")
  func ringShape() throws {
    let gift = RingGift(callee: "did:peer:2.EzCallee", token: Data(repeating: 5, count: 32))

    #expect(RingItems.parse(body(RingItems.item(gift))) == gift)
    for text in [
      #"{"callee":"not a did","token":"AQ"}"#,
      #"{"callee":"did:peer:2.EzCallee","token":"AQ"}"#, #"{"token":"AQ"}"#,
    ] {
      #expect(RingItems.parse(try JSONObject(parsing: text)) == nil)
    }
  }
}
