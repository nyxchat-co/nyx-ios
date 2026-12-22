import CryptoKit
import Foundation
import NyxFixtures
import Testing

@testable import NyxProtocol

/// The delete frames against the shared vectors (`delete_frames_fixture.json`, nyx-android's own
/// file, which the gateway reads as well, and `whistle_erase_fixture.json`, the gateway's): a frame
/// is a JSON document of `id`, `type`, `from`, `to` (one DID) and `body`; `chat-delete` and the
/// whistle `erase` carry an empty body, and a `group-leave` carries `erase: true` only when the
/// leaver asked for it.
@Suite
struct DeleteFramesFixtureTests {
  private let fixture: JSONObject
  private let gatewayErase: String

  init() throws {
    fixture = try JSONObject(
      parsing: String(decoding: Fixtures.data("delete_frames_fixture.json"), as: UTF8.self))
    gatewayErase = String(
      decoding: try Fixtures.data("whistle_erase_fixture.json"), as: UTF8.self)
  }

  private func frame(_ name: String) throws -> JSONObject {
    try #require(fixture.optJSONObject(name), "\(name)")
  }

  private func to(_ frame: JSONObject) throws -> String {
    try #require(frame.optJSONArray("to")?.optString(0), "to")
  }

  @Test("the fixtures are the files PROVENANCE.md pins")
  func fixturesArePinned() throws {
    let provenance = String(decoding: try Fixtures.data("PROVENANCE.md"), as: UTF8.self)

    for name in ["delete_frames_fixture.json", "whistle_erase_fixture.json"] {
      let row = try #require(
        provenance.split(separator: "\n").first { $0.hasPrefix("| `\(name)` |") }, "\(name)")
      let pinned = try #require(row.split(separator: "`").dropLast().last)
      let digest = SHA256.hash(data: try Fixtures.data(name)).map { String(format: "%02x", $0) }
        .joined()
      #expect(digest == String(pinned), "\(name)")
    }
  }

  @Test("builds the chat-delete frame the fixture holds")
  func buildsTheChatDelete() throws {
    let expected = try frame("chat_delete")

    let built = ChatDeleteCodec.frame(
      from: expected.optString("from"), to: try to(expected), id: expected.optString("id"))

    #expect(try JSONObject(parsing: built) == expected)
    #expect(built == expected.serialized())
  }

  @Test("builds the group-leave bodies the fixture holds, with and without erase")
  func buildsTheGroupLeaves() throws {
    for (name, erase) in [("group_leave_plain", false), ("group_leave_erase", true)] {
      let expected = try frame(name)
      let body = try #require(expected.optJSONObject("body"))

      let leave = try #require(GroupLeaveBody.decode(.object(body)), "\(name)")

      #expect(leave.erase == erase, "\(name)")
      #expect(leave.encoded() == body, "\(name)")
      let built = ControlEnvelope.frame(
        .groupLeave, body: leave.encoded(), from: expected.optString("from"),
        to: try to(expected), id: expected.optString("id"))
      #expect(built == expected.serialized(), "\(name)")
    }
  }

  @Test("builds the whistle erase byte for byte as the fixtures hold it")
  func buildsTheWhistleErase() throws {
    let expected = try frame("whistle_erase")

    let built = WhistleEraseCodec.envelope(
      id: expected.optString("id"), whistleDid: expected.optString("from"),
      openerDid: try to(expected))
    let gateway = try JSONObject(parsing: gatewayErase)
    let gatewayBuilt = WhistleEraseCodec.envelope(
      id: gateway.optString("id"), whistleDid: gateway.optString("from"),
      openerDid: try to(gateway))

    #expect(built == expected.serialized())
    #expect(gatewayBuilt == gateway.serialized())
    // The writer escapes `/` as org.json does, which the gateway's file does not: the same document
    #expect(try JSONObject(parsing: gatewayBuilt) == gateway)
    #expect(gateway.keys == ["id", "type", "from", "to", "body"])
  }

  @Test("names the types the fixture does")
  func namesTheTypes() throws {
    #expect(try frame("chat_delete").optString("type") == DIDCommType.chatDelete.rawValue)
    #expect(try frame("group_leave_plain").optString("type") == DIDCommType.groupLeave.rawValue)
    #expect(try frame("group_leave_erase").optString("type") == DIDCommType.groupLeave.rawValue)
    #expect(try frame("whistle_erase").optString("type") == DIDCommType.whistleErase.rawValue)
  }
}
