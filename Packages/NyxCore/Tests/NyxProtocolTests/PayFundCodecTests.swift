import Testing

@testable import NyxProtocol

struct PayFundCodecTests {
  private func items(_ count: Int) -> [PayFundCodec.Item] {
    (0..<count).map { PayFundCodec.Item(did: "did:peer:2.\($0)", kind: "in", token: "t\($0)") }
  }

  @Test("writes the items in order", arguments: [1, 2, 64])
  func members(count: Int) throws {
    let members = try #require(PayFundCodec.members(items: items(count)))
    let written = try #require(members.optJSONArray("items"))

    #expect(written.count == count)
    #expect(written.optJSONObject(count - 1)?.optString("did") == "did:peer:2.\(count - 1)")
    #expect(written.optJSONObject(0)?.optString("kind") == "in")
    #expect(written.optJSONObject(0)?.optString("token") == "t0")
  }

  @Test("writes no frame of no item or of more than the limit", arguments: [0, 65])
  func refusesTheWrongCount(count: Int) {
    #expect(PayFundCodec.members(items: items(count)) == nil)
  }

  @Test(
    "reads the word of each item",
    arguments: [
      (#"{"results":["ok"]}"#, 1, [PayFundCodec.Answer.ok]),
      (#"{"results":["ok","already","spent","invalid","gone"]}"#, 5, PayFundCodec.Answer.allCases),
    ])
  func answers(body: String, count: Int, expected: [PayFundCodec.Answer]) {
    #expect(PayFundCodec.answers(of: body, count: count) == expected)
  }

  @Test(
    "reads no answer from a reply that is not the contract's",
    arguments: [
      ("not json", 1), (#"{}"#, 1), (#"{"results":["ok","ok"]}"#, 1),
      (#"{"results":["maybe"]}"#, 1),
      (#"{"results":[1]}"#, 1), (#"{"results":"ok"}"#, 1),
    ])
  func refusesOtherReplies(body: String, count: Int) {
    #expect(PayFundCodec.answers(of: body, count: count) == nil)
  }
}
