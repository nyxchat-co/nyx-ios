import Foundation
import NyxFixtures
import Testing

@testable import NyxCallProtocol
@testable import NyxProtocol

/// The frames of the mediator's own fixtures (`navia-server/tests/fixtures/calls`), against what
/// this app builds and reads.
struct MediatorFixtureTests {
  private func fixture(_ name: String) throws -> JSONObject {
    try JSONObject(parsing: String(decoding: Fixtures.data("calls/\(name).json"), as: UTF8.self))
  }

  private func body(_ name: String) throws -> JSONObject {
    try #require(try fixture(name).optJSONObject("body"))
  }

  /// `alice_rings_bob.token` of navia's `call_token_kat.json`; the fixtures carry it as `auth`.
  private static let token = Data(base64Encoded: "dB0Z2rNksomqd+4DJPlaUZWOLHsu+X4w2x8OTAha55U=")!

  private let jwe = """
    {"protected":"eyJhbGciOiJFQ0RILTFQVStBMjU2S1ciLCJlbmMiOiJBMjU2Q0JDLUhTNTEyIn0","recipients":[{"header":{"kid":"did:peer:2.Ez6LSpeer#key-1"},"encrypted_key":"AAAA"}],"iv":"BBBB","ciphertext":"CCCC","tag":"DDDD"}
    """

  @Test("an offer's relay body has the members and the ring wake of call-relay-ring")
  func ringRelay() throws {
    let expected = try body("call-relay-ring")
    var members = try #require(
      CallRelay.members(
        kind: .offer, next: "did:peer:2.Ez6LSpeer", token: Self.token, jwe: jwe, wake: .ring))
    members.put("session", "session-nonce-from-the-AUTH-ACK")
    #expect(Set(members.keys) == Set(expected.keys))
    for key in expected.keys { #expect(members[key] == expected[key], "member \(key)") }
  }

  @Test("an ice relay body has no wake and a 60 s ttl, as call-relay-plain says with 30")
  func plainRelay() throws {
    let expected = try body("call-relay-plain")
    let members = try #require(
      CallRelay.members(
        kind: .ice, next: "did:peer:2.Ez6LSpeer", token: Self.token, jwe: jwe, wake: nil))
    #expect(members["wake"] == nil)
    #expect(members.optLong("ttl_s") == 60)
    for key in ["next", "auth", "json"] { #expect(members[key] == expected[key]) }
    #expect(Set(members.keys).union(["session"]) == Set(expected.keys))
  }

  @Test("the end of an unanswered call asks for a cancel, with the long ttl of an end")
  func cancelRelay() throws {
    let members = try #require(
      CallRelay.members(
        kind: .end, next: "did:peer:2.Ez6LSpeer", token: Self.token, jwe: jwe, wake: .cancel))

    #expect(members.optJSONObject("wake")?.optString("kind") == "cancel")
    #expect(members.optLong("ttl_s") == 86_400)
  }

  @Test("a relay body carries the ring token as auth, in base64url, and names no sender")
  func relayCarriesAuthAndNoSender() throws {
    let members = try #require(
      CallRelay.members(
        kind: .offer, next: "did:peer:2.Ez6LSpeer", token: Self.token, jwe: jwe, wake: .ring))

    #expect(members.optString("auth") == "dB0Z2rNksomqd-4DJPlaUZWOLHsu-X4w2x8OTAha55U")
    #expect(members["sender"] == nil)
    #expect(!(members.serialized() ?? "").contains("did:peer:2.Ez6LSours"))
  }

  /// `alice_rings_bob.verifier` of navia's `call_token_kat.json`.
  private static let verifier = Data(
    base64Encoded: "7m8JfqBR43ZZpK/g3BrhEAWDiaQl6gfkE6QhSeeRV/o=")!

  /// The frame this app writes for `type` with `members`, in the fixture's ids and DIDs.
  private func frame(_ fixture: JSONObject, _ members: JSONObject) throws -> JSONObject {
    let text = try #require(
      MediatorPlaintext.control(
        type: fixture.optString("type"), session: "session-nonce-from-the-AUTH-ACK",
        members: members, id: fixture.optString("id"), from: fixture.optString("from"),
        mediatorDID: "did:peer:2.Ez6LSmediator"))
    return try JSONObject(parsing: text)
  }

  /// Every member of `expected`, and of its body, is in `actual` with the same value, and none
  /// else: the order of the members is the sender's.
  private func expectSameMembers(_ actual: JSONObject, _ expected: JSONObject, _ name: String) {
    #expect(Set(actual.keys) == Set(expected.keys), "\(name)")
    for key in expected.keys where key != "body" {
      #expect(actual[key] == expected[key], "\(name) \(key)")
    }
    let (actualBody, expectedBody) = (actual.optJSONObject("body"), expected.optJSONObject("body"))
    #expect(Set(actualBody?.keys ?? []) == Set(expectedBody?.keys ?? []), "\(name) body")
    for key in expectedBody?.keys ?? [] {
      #expect(actualBody?[key] == expectedBody?[key], "\(name) body \(key)")
    }
  }

  @Test("a call-auth sets the verifier as the mediator's fixture has it, and null clears it")
  func callAuthFrames() throws {
    for (name, verifier) in [("call-auth", Self.verifier), ("call-auth-clear", nil)] {
      let expected = try fixture(name)
      let actual = try frame(expected, MediatorPlaintext.callAuthMembers(verifier: verifier))
      expectSameMembers(actual, expected, name)
    }
  }

  @Test("the AUTH of a callable chat DID advertises call and call_auth as the mediator's fixture")
  func advertiseCallAuth() throws {
    let expected = try fixture("advertise-call-auth")
    let members = AdvertiseAttrs.of(.chat).callable(peer: "did:peer:2.Ez6LSpeer").members(
      backgroundDeliveryOn: true, callListed: true, callVerifier: Self.verifier, pushListed: true)
    let actual = try frame(expected, members)
    expectSameMembers(actual, expected, "advertise-call-auth")
  }

  @Test("the ice-servers reply is a grant of relay urls with the username to release")
  func grant() throws {
    let text = String(decoding: try Fixtures.data("calls/ice-servers-reply.json"), as: UTF8.self)
    let reply = try JSONObject(parsing: text)
    let bodyText = try #require(reply.optJSONObject("body")?.serialized())
    let grant = try #require(IceServersGrant.parse(body: bodyText))
    #expect(grant.ttlSeconds == 600)
    #expect(grant.refreshAfterSeconds == 480)
    #expect(grant.servers.count == 1)
    #expect(grant.servers[0].urls.count == 4)
    #expect(grant.usernames == ["1796000000:3f9a1c5e7b2d4a60c8e1f402"])
    let release = try body("ice-servers-release")
    #expect(
      CallRelay.releaseMembers(username: grant.usernames[0]).optString("username")
        == release.optString("username"))
  }

  @Test("a lifetime out of range counts as the usual one", arguments: [0, -1, 86_401, Int64.max])
  func lifetimeOutOfRange(ttl: Int64) throws {
    let body =
      #"{"ttl_s":\#(ttl),"ice_transport_policy":"relay","ice_servers":[{"urls":["turns:t.example:5349"],"username":"u","credential":"c"}]}"#
    #expect(try #require(IceServersGrant.parse(body: body)).ttlSeconds == 600)
  }

  @Test("a grant drops STUN urls and is nil when no TURN url is left")
  func stunDropped() {
    let mixed = """
      {"ttl_s":600,"ice_transport_policy":"relay","ice_servers":[{"urls":["stun:stun.example:3478","turns:t.example:5349?transport=tcp"],"username":"u","credential":"c"}]}
      """
    #expect(
      IceServersGrant.parse(body: mixed)?.servers.first?.urls == [
        "turns:t.example:5349?transport=tcp"
      ])
    let onlyStun =
      #"{"ice_transport_policy":"relay","ice_servers":[{"urls":["stun:stun.example:3478"],"username":"u","credential":"c"}]}"#
    #expect(IceServersGrant.parse(body: onlyStun) == nil)
  }

  @Test(
    "a grant with another policy or none is refused",
    arguments: [
      #","ice_transport_policy":"all""#, #","ice_transport_policy":null"#, "",
    ])
  func policyRequired(_ policy: String) {
    let body =
      #"{"ttl_s":600\#(policy),"ice_servers":[{"urls":["turns:t.example:5349"],"username":"u","credential":"c"}]}"#
    #expect(IceServersGrant.parse(body: body) == nil)
  }

  @Test(
    "the nacks read as the failures the screens word",
    arguments: [
      ("nack-not-callable", CallFailure.notCallable),
      ("nack-rate-limited", CallFailure.rateLimited),
      ("nack-unavailable", CallFailure.unavailable),
    ])
  func nacks(name: String, failure: CallFailure) throws {
    let text = try #require(try body(name).serialized())
    #expect(CallFailure.of(MediatorDirectFrame.nackOf(text).code) == failure)
  }

  @Test("the call-lane delivery is a queued delivery that names its lane and age")
  func callLaneDelivery() throws {
    let delivery = try fixture("call-lane-delivery")
    #expect(delivery.optString("lane") == "call")
    #expect(delivery.optLong("age_ms") == 1840)
    #expect(delivery.optJSONObject("json") != nil)
  }
}
