import NyxFoundation
import NyxProtocol
import Testing

/// The `sent` item's `sent_at`: when the message left the device that wrote it.
struct SyncSentItemTests {
  @Test(
    "a sent_at that is no positive number counts as absent",
    arguments: [
      (#","sent_at":1700000000000"#, 1_700_000_000_000), ("", nil), (#","sent_at":0"#, nil),
      (#","sent_at":-5"#, nil), (#","sent_at":"soon""#, nil),
    ] as [(String, Int64?)])
  func decodesSentAt(member: String, expected: Int64?) throws {
    let json = try JSONObject(parsing: #"{"t":"sent","conv":"c","inner":{}\#(member)}"#)

    guard case .sent(_, _, let sentAt)? = SyncItem.decode(json) else {
      Issue.record("not a sent item")
      return
    }

    #expect(sentAt == expected)
  }

  @Test("a sent item writes sent_at only where it has one")
  func encodesSentAt() {
    let said = SyncItem.sent(conv: "c", inner: JSONObject(), sentAt: 5).encoded()
    let silent = SyncItem.sent(conv: "c", inner: JSONObject()).encoded()

    #expect(said.optLong("sent_at") == 5)
    #expect(!silent.has("sent_at"))
  }
}
