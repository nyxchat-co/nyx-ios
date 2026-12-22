import Testing

@testable import NyxProtocol

@Suite
struct PinBodyTests {
  private static let did = "did:peer:2.Ez6LSAliceKeyAgreement.Vz6MkAliceSigning"

  fileprivate struct Case: Sendable, CustomTestStringConvertible {
    let name: String
    let members: String
    let expected: PinBody?
    var testDescription: String { name }
  }

  fileprivate static let cases: [Case] = [
    Case(
      name: "pin for a day", members: #""id":"m1","from":"\#(did)","pin":true,"until":1000,"at":5"#,
      expected: PinBody(targetId: "m1", targetSender: did, until: 1000, at: 5)),
    Case(
      name: "pin forever", members: #""id":"m1","from":"\#(did)","pin":true,"until":0,"at":5"#,
      expected: PinBody(targetId: "m1", targetSender: did, until: 0, at: 5)),
    Case(
      name: "unpin ignores until",
      members: #""id":"m1","from":"\#(did)","pin":false,"until":9,"at":6"#,
      expected: PinBody(targetId: "m1", targetSender: did, until: nil, at: 6)),
    Case(
      name: "extra members are ignored",
      members: #""id":"m1","from":"\#(did)","pin":false,"at":6,"x":[1]"#,
      expected: PinBody(targetId: "m1", targetSender: did, until: nil, at: 6)),
    Case(
      name: "at past 32 bits", members: #""id":"m1","from":"\#(did)","pin":false,"at":4294967296"#,
      expected: PinBody(targetId: "m1", targetSender: did, until: nil, at: 4_294_967_296)),
    Case(
      name: "until is negative",
      members: #""id":"m1","from":"\#(did)","pin":true,"until":-1,"at":5"#,
      expected: nil),
    Case(
      name: "pin without until", members: #""id":"m1","from":"\#(did)","pin":true,"at":5"#,
      expected: nil),
    Case(
      name: "until is not an integer",
      members: #""id":"m1","from":"\#(did)","pin":true,"until":"soon","at":5"#, expected: nil),
    Case(
      name: "pin is not a boolean", members: #""id":"m1","from":"\#(did)","pin":"true","at":5"#,
      expected: nil),
    Case(name: "pin is missing", members: #""id":"m1","from":"\#(did)","at":5"#, expected: nil),
    Case(
      name: "at is zero", members: #""id":"m1","from":"\#(did)","pin":false,"at":0"#, expected: nil),
    Case(
      name: "at is a double", members: #""id":"m1","from":"\#(did)","pin":false,"at":5.5"#,
      expected: nil),
    Case(
      name: "from is blank", members: #""id":"m1","from":" ","pin":false,"at":5"#, expected: nil),
    Case(
      name: "from is over the DID limit",
      members:
        #""id":"m1","from":"\#(String(repeating: "d", count: ReplyToCodec.maxDIDBytes + 1))","pin":false,"at":5"#,
      expected: nil),
    Case(
      name: "id breaks the id rule", members: #""id":"","from":"\#(did)","pin":false,"at":5"#,
      expected: nil),
  ]

  @Test("reads a pin frame as the wire says", arguments: cases)
  fileprivate func readsAPin(_ row: Case) throws {
    let body = try JSONValue.object(JSONObject(parsing: "{\(row.members)}"))

    #expect(PinBody.decode(body) == row.expected)
  }

  @Test("writes the members in order and leaves until out of an unpin")
  func writesAPin() throws {
    let pin = PinBody(targetId: "m1", targetSender: "did:a", until: 0, at: 5)
    let unpin = PinBody(targetId: "m1", targetSender: "did:a", until: nil, at: 6)

    #expect(
      pin.encoded().serialized() == #"{"id":"m1","from":"did:a","pin":true,"until":0,"at":5}"#)
    #expect(unpin.encoded().serialized() == #"{"id":"m1","from":"did:a","pin":false,"at":6}"#)
    let sent = try JSONObject(parsing: pin.frame(from: "did:a", to: "did:b"))
    #expect(sent.optString("type", fallback: "") == DIDCommType.pin.rawValue)
    #expect(PinBody.decode(sent.opt("body")) == pin)
    #expect(PinBody.decode(nil) == nil)
  }
}
