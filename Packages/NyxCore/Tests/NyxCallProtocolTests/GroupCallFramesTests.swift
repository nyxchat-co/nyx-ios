import Foundation
import NyxProtocol
import Testing

@testable import NyxCallProtocol

@Suite("Group call frames")
struct GroupCallFramesTests {
  private let secret = GroupCallSecret.random()
  private let callId = "6f1c2b3a-0d4e-4f5a-8b6c-7d8e9f0a1b2c"

  @Test("a start survives its own frame, video and audio only")
  func startRoundTrip() throws {
    for video in [false, true] {
      let start = GroupCallStartBody(
        groupId: "g1", callId: callId, secret: secret, video: video)
      let frame = try JSONObject(
        parsing: GroupCallStartBody.frameOf(start, from: "did:a", to: "did:b"))

      #expect(frame.optString("type") == DIDCommType.gcallStart.rawValue)
      #expect(GroupCallStartBody.decode(frame.opt("body")) == start)
    }
  }

  @Test("a start with a short secret, a bad call id or no audio is dropped")
  func startRefusals() throws {
    func body(_ edit: (inout JSONObject) throws -> Void) throws -> JSONValue {
      var object = GroupCallStartBody(
        groupId: "g1", callId: callId, secret: secret, video: false
      ).encoded()
      try edit(&object)
      return .object(object)
    }

    #expect(GroupCallStartBody.decode(try body { $0.put("secret", "AAEC") }) == nil)
    #expect(GroupCallStartBody.decode(try body { $0.put("call_id", "not-a-uuid") }) == nil)
    #expect(GroupCallStartBody.decode(try body { $0.put("media", JSONArray(["video"])) }) == nil)
    #expect(GroupCallStartBody.decode(try body { $0.put("group_id", "") }) == nil)
    #expect(GroupCallStartBody.decode(nil) == nil)
  }

  @Test("an end carries the group and the call, and nothing else")
  func endRoundTrip() throws {
    let end = GroupCallEndBody(groupId: "g1", callId: callId)
    let frame = try JSONObject(parsing: GroupCallEndBody.frameOf(end, from: "did:a", to: "did:b"))

    #expect(frame.optString("type") == DIDCommType.gcallEnd.rawValue)
    #expect(GroupCallEndBody.decode(frame.opt("body")) == end)
    #expect(frame.optJSONObject("body")?.count == 2)
  }

  @Test("the open frame names the room and the verifier, never the secret")
  func openMembers() {
    let members = GroupCallControl.openMembers(did: "did:a", secret: secret)

    #expect(members.optString("room") == secret.room)
    #expect(members.optString("room_auth") == secret.roomAuth)
    #expect(members.optString("did") == "did:a")
    #expect(!(members.serialized() ?? "").contains(secret.encoded))
  }

  @Test("a join grant needs a wss SFU, a token and a relay-only TURN list")
  func joinGrant() {
    func reply(sfu: String, policy: String) -> String {
      """
      {"sfu":"\(sfu)","token":"jwt","ice_transport_policy":"\(policy)","ttl_s":600,\
      "ice_servers":[{"urls":["turns:turn.example:443?transport=tcp"],"username":"1:ab","credential":"c"}]}
      """
    }

    #expect(
      GroupCallJoinGrant.parse(body: reply(sfu: "wss://sfu.example", policy: "relay"))?.token
        == "jwt")
    #expect(GroupCallJoinGrant.parse(body: reply(sfu: "ws://sfu.example", policy: "relay")) == nil)
    #expect(GroupCallJoinGrant.parse(body: reply(sfu: "wss://sfu.example", policy: "all")) == nil)
  }

  @Test("data messages carry a key or a need, and refuse a short key")
  func dataMessages() {
    let key = GroupCallDataMessage.key(
      call: callId, pid: "p", index: 3, key: Data(repeating: 7, count: 32))
    let need = GroupCallDataMessage.need(call: callId, pid: "p")

    #expect(GroupCallDataMessage.decode(key.encoded()) == key)
    #expect(GroupCallDataMessage.decode(need.encoded()) == need)
    #expect(GroupCallDataMessage.decode(Data("{\"t\":\"key\"}".utf8)) == nil)
    #expect(GroupCallDataMessage.decode(Data([0xff, 0x00])) == nil)
    let short = GroupCallDataMessage.key(call: callId, pid: "p", index: 0, key: Data([1, 2]))
    #expect(GroupCallDataMessage.decode(short.encoded()) == nil)
  }
}
