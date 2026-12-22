import Foundation
import NyxFixtures
import Testing

@testable import NyxCallProtocol

/// The key wire of a group call against the vector both apps pin (`group-calls-vectors.json`): the
/// raw key bytes the frame cryptor is given, and the `key` message.
@Suite("GroupCallKeyWire")
struct GroupCallKeyWireTests {
  private let vector: [String: Any]

  init() throws {
    let data = try Fixtures.data("group-calls-vectors.json")
    vector = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
  }

  private func hexBytes(_ name: String) throws -> Data {
    let text = try #require(vector[name] as? String)
    return Data(
      stride(from: 0, to: text.count, by: 2).map {
        let start = text.index(text.startIndex, offsetBy: $0)
        return UInt8(text[start..<text.index(start, offsetBy: 2)], radix: 16)!
      })
  }

  @Test("the key message carries the raw key bytes the provider is given")
  func keyMessage() throws {
    let call = try #require(vector["call_id"] as? String)
    let pid = try #require(vector["pid"] as? String)
    let json = try #require(vector["key_message_json"] as? String)
    let key = try hexBytes("key_hex")
    let expected = GroupCallDataMessage.key(call: call, pid: pid, index: 0, key: key)

    #expect(key == (try hexBytes("key_provider_bytes_hex")))
    #expect(GroupCallDataMessage.decode(Data(json.utf8)) == expected)
    #expect(GroupCallDataMessage.decode(expected.encoded()) == expected)
  }

  @Test("the salt is the UTF-8 of the call id and the magic is NYX-GCALL")
  func saltAndMagic() throws {
    let call = try #require(vector["call_id"] as? String)

    #expect(GroupCallKeyWire.ratchetSalt(callId: call) == Data(call.utf8))
    #expect(GroupCallKeyWire.magicBytes == Data("NYX-GCALL".utf8))
  }
}
