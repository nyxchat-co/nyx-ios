import NyxFoundation
import Testing

@testable import NyxProtocol

/// The body of a `gcall-handled`, which another device of the account reads.
struct CallHandledBodyTests {
  @Test(
    "a body is written and read with these names",
    arguments: [
      (
        CallHandledBody(groupId: "g1", callId: "c1", how: .joined),
        #"{"group_id":"g1","call_id":"c1","how":"joined"}"#
      ),
      (CallHandledBody(callId: "c1", how: .declined), #"{"call_id":"c1","how":"declined"}"#),
    ])
  func codec(word: CallHandledBody, json: String) throws {
    let written = try JSONObject(parsing: json)
    #expect(word.encoded() == written)
    #expect(CallHandledBody.decode(.object(written)) == word)
  }

  @Test(
    "a body that names no call, no known way or an empty group is dropped",
    arguments: [
      #"{"how":"declined"}"#, #"{"call_id":"","how":"declined"}"#, #"{"call_id":"c1"}"#,
      #"{"call_id":"c1","how":"later"}"#, #"{"group_id":"","call_id":"c1","how":"joined"}"#,
    ])
  func dropped(json: String) throws {
    #expect(CallHandledBody.decode(.object(try JSONObject(parsing: json))) == nil)
  }
}
