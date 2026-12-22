import Foundation
import NyxFoundation
import NyxProtocol
import Testing

@testable import NyxCallProtocol

/// The ring wake of a group call: the token and verifier against the vector Android checks too,
/// made with HKDF-SHA256 outside Swift, the ring key frame and the relay that carries the ring.
@Suite("GroupCallRing")
struct GroupCallRingTests {
  private let key = Data(0..<32)
  private let did = "did:peer:2.EzMemberGroupDid"

  @Test("derives a member's token and its verifier from its ring key, as the vector says")
  func vector() {
    #expect(
      Base64Url.encode(GroupCallRing.token(key: key, did: did))
        == "1xM_C_XqsiFMQC7YqobxFeIkcZb03Fg2e-a9n9Aa94I")
    #expect(
      Base64Url.encode(GroupCallRing.verifier(key: key, did: did))
        == "5zAzu7QKmPge68bE91nXW0zmdCPNBJt3Ezpa164gEgw")
    #expect(
      GroupCallRing.token(key: key, did: did + "2") != GroupCallRing.token(key: key, did: did))
  }

  @Test("the relay rings the member for 45 s with the token, and the inner message names the call")
  func relay() throws {
    let token = GroupCallRing.token(key: key, did: did)
    let members = try #require(
      GroupCallRing.relayMembers(next: did, token: token, jwe: #"{"protected":"x"}"#))

    #expect(members.optString("next") == did)
    #expect(members.optString("auth") == Base64Url.encode(token))
    #expect(members.optJSONObject("wake")?.optString("kind") == "ring")
    #expect(members.optLong("ttl_s") == 45)
    #expect(GroupCallRing.relayMembers(next: did, token: token, jwe: "not json") == nil)

    let message = try JSONObject(
      parsing: try #require(
        GroupCallRing.message(groupId: "g1", callId: "c1", from: "did:a", to: did)))
    #expect(message.optString("type") == GroupCallRing.type)
    #expect(message.optJSONObject("body")?.optString("call_id") == "c1")
  }

  @Test(
    "a ring key frame reads back only with a group id, a 32-byte key and a positive n",
    arguments: [
      (#"{"group_id":"g1","key":"AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8","n":7}"#, true),
      (#"{"group_id":"g1","key":"AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHg","n":7}"#, false),
      (#"{"group_id":"","key":"AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8","n":7}"#, false),
      (#"{"group_id":"g1","key":"AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8","n":0}"#, false),
      (#"{"group_id":"g1","key":"AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8","n":"7"}"#, false),
      (#"{"group_id":"g1","key":"AAECAwQFBgcICQoLDA0ODxAREhMUFRYXGBkaGxwdHh8="}"#, false),
    ])
  func ringKeyBody(json: String, reads: Bool) throws {
    let body = GroupRingKeyBody.decode(.object(try JSONObject(parsing: json)))
    #expect((body != nil) == reads)
    if let body {
      #expect(body == GroupRingKeyBody(groupId: "g1", key: key, n: 7))
      #expect(GroupRingKeyBody.decode(.object(body.encoded())) == body)
    }
  }

  @Test("a ring key frame goes from the sender's DID to the member, typed gcall-ring-key")
  func ringKeyFrame() throws {
    let frame = try JSONObject(
      parsing: GroupRingKeyBody.frameOf(
        GroupRingKeyBody(groupId: "g1", key: key, n: 7), from: "did:a", to: did))
    #expect(frame.optString("type") == "https://didcomm.org/navia/1.0/gcall-ring-key")
    #expect(frame.optString("from") == "did:a")
    #expect(frame.optJSONArray("to")?.optString(0) == did)
  }
}
