import Foundation
import NyxFixtures
import NyxFoundation
import Testing

@testable import NyxProtocol

/// The slot frames against the fixtures of navia-server's `tests/fixtures/slot/`.
struct SlotExchangeTests {
  private func body(_ name: String) throws -> JSONObject {
    let frame = try JSONObject(
      parsing: String(decoding: Fixtures.data("slot/\(name)"), as: UTF8.self))
    return try #require(frame.optJSONObject("body"))
  }

  @Test("the members of a put, take and drop are the fixtures' members")
  func members() throws {
    let put = try body("slot-put.json")
    let take = try body("slot-take.json")
    let id = put.optString("id")
    let blob = put.optString("blob")

    #expect(
      SlotExchange.putMembers(id: id, blob: blob, ttlSeconds: 86400)?.optString("blob") == blob)
    #expect(
      SlotExchange.putMembers(id: id, blob: blob, ttlSeconds: 86400)?.optLong("ttl_s") == 86400)
    let claim = try #require(Base64Url.decode(take.optString("claim")))
    #expect(
      SlotExchange.takeMembers(id: id, claim: claim)?.optString("claim") == take.optString("claim"))
    #expect(SlotExchange.dropMembers(id: id)?.optString("id") == id)
  }

  @Test("a short blob, a short claim and a bad id make no frame")
  func refusals() throws {
    let put = try body("slot-put.json")
    let id = put.optString("id")

    #expect(
      SlotExchange.putMembers(id: id, blob: String(put.optString("blob").dropLast()), ttlSeconds: 1)
        == nil)
    #expect(SlotExchange.takeMembers(id: id, claim: Data(count: 15)) == nil)
    #expect(SlotExchange.dropMembers(id: "short") == nil)
  }

  @Test("the answer is read only for its own id, with a blob of exactly 4134 characters")
  func reply() throws {
    let answer = try #require(try body("slot-take-reply.json").serialized())
    let id = try body("slot-put.json").optString("id")

    #expect(SlotExchange.isReply(answer, for: id))
    #expect(SlotExchange.blob(of: answer, for: id)?.count == 4134)
    #expect(SlotExchange.blob(of: answer, for: "AAAAAAAAAAAAAAAAAAAAAA") == nil)
    #expect(SlotExchange.blob(of: #"{"id":"\#(id)","blob":"short"}"#, for: id) == nil)
  }
}
