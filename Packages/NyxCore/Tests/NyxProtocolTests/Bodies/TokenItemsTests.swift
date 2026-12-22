import Foundation
import NyxFoundation
import Testing

@testable import NyxProtocol

/// The `tokens` item the main device gives its linked devices (navia's
/// `docs/protocol.md`, 7.7).
struct TokenItemsTests {
  private func body(_ item: SyncItem) -> JSONObject {
    guard case .linking(_, let body) = item else { return JSONObject() }
    return body
  }

  @Test("a tokens item splits by size and anything not exactly its shape is dropped")
  func tokensSplitAndShape() throws {
    let tokens = (0...TokenItems.perItem).map { Data([UInt8($0), 1]) }
    let items = TokenItems.items(epoch: "2026-12", tokens: tokens)

    let sizes = items.compactMap { TokenItems.parse(body($0))?.tokens.count }
    #expect(sizes == [TokenItems.perItem, 1])
    for text in [
      #"{"epoch":"2026-13","tokens":["AQ"]}"#, #"{"epoch":"2026-12","tokens":[]}"#,
      #"{"epoch":"2026-12","tokens":["not base64!"]}"#, #"{"epoch":"2026-12"}"#,
    ] {
      #expect(TokenItems.parse(try JSONObject(parsing: text)) == nil)
    }
  }
}
