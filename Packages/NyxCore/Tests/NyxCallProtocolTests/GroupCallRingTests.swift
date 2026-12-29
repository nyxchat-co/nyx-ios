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

  /// The members as Android writes them.
  @Test(
    "a ring and its cancel are written byte for byte as Android's, and name the call",
    arguments: [
      (CallRelay.Wake.ring, 31, "ring", "gcall-ring"), (.cancel, 60, "cancel", "gcall-end"),
    ] as [(CallRelay.Wake, Int64, String, String)])
  func relay(wake: CallRelay.Wake, ttlS: Int64, kind: String, type: String) throws {
    let token = GroupCallRing.token(key: key, did: did)
    let members = try #require(
      GroupCallRing.relayMembers(
        wake, next: did, token: token, ttlS: ttlS, jwe: #"{"protected":"x"}"#))
    #expect(
      members.serialized() == """
        {"next":"did:peer:2.EzMemberGroupDid","auth":"1xM_C_XqsiFMQC7YqobxFeIkcZb03Fg2e-a9n9Aa94I",\
        "ttl_s":\(ttlS),"json":{"protected":"x"},"wake":{"kind":"\(kind)"}}
        """)
    #expect(
      GroupCallRing.relayMembers(wake, next: did, token: token, ttlS: ttlS, jwe: "not json") == nil)

    let message = try JSONObject(
      parsing: try #require(
        GroupCallRing.message(
          wake, groupId: "8C5D2F7A-3B1E-4C9D-A6F0-1E2D3C4B5A69",
          callId: "6f1c2b3a-0d4e-4f5a-8b6c-7d8e9f0a1b2c", from: "did:a", to: did)))
    #expect(message.optString("type") == "https://didcomm.org/navia/1.0/\(type)")
    #expect(
      message.optJSONObject("body")?.serialized()
        == #"{"group_id":"8C5D2F7A-3B1E-4C9D-A6F0-1E2D3C4B5A69","call_id":"6f1c2b3a-0d4e-4f5a-8b6c-7d8e9f0a1b2c"}"#
    )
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
