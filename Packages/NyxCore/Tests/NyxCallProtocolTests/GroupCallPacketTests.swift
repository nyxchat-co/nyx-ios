import CryptoKit
import Foundation
import NyxFixtures
import Testing

@testable import NyxCallProtocol

/// The data-channel packet against the vector both apps pin, and the rules that keep every packet
/// the same size and bound to one sender and one recipient.
@Suite("GroupCallPacket")
struct GroupCallPacketTests {
  private let key = Data(repeating: 7, count: 32)

  private func hex(_ text: String) -> Data {
    Data(
      stride(from: 0, to: text.count, by: 2).map {
        let start = text.index(text.startIndex, offsetBy: $0)
        return UInt8(text[start..<text.index(start, offsetBy: 2)], radix: 16)!
      })
  }

  @Test("the vector gives the same packet, and the packet opens to the vector's body")
  func vector() throws {
    let json = try #require(
      try JSONSerialization.jsonObject(with: Fixtures.data("group-calls-vectors.json"))
        as? [String: Any])
    let vector = try #require(json["data_channel"] as? [String: String])
    func field(_ name: String) throws -> String { try #require(vector[name]) }
    let key = hex(try field("dc_key_hex"))
    let sender = try field("sender_pid")
    let recipient = try field("recipient_pid")
    let body = hex(try field("body_hex"))
    let packet = hex(try field("packet_hex"))

    #expect(
      GroupCallPacket.seal(
        body, key: key, sender: sender, recipient: recipient, nonce: hex(try field("nonce_hex")))
        == packet)
    #expect(GroupCallPacket.open(packet, key: key, sender: sender, recipient: recipient) == body)
  }

  @Test(
    "every body length, a cover and the longest body included, gives one packet size",
    arguments: [0, 1, 300, 1_400, GroupCallPacket.maxBody])
  func sizes(length: Int) throws {
    let body = Data(repeating: 9, count: length)
    let packet = try #require(GroupCallPacket.seal(body, key: key, sender: "a", recipient: "b"))

    #expect(packet.count == 2_048)
    #expect(GroupCallPacket.open(packet, key: key, sender: "a", recipient: "b") == body)
  }

  @Test("a body that does not fit makes no packet")
  func tooLong() {
    let body = Data(count: GroupCallPacket.maxBody + 1)
    #expect(GroupCallPacket.seal(body, key: key, sender: "a", recipient: "b") == nil)
  }

  @Test(
    "a packet replayed to another recipient, under another sender, another key or another size opens nothing"
  )
  func refused() throws {
    let packet = try #require(
      GroupCallPacket.seal(Data([1, 2, 3]), key: key, sender: "a", recipient: "b"))

    #expect(GroupCallPacket.open(packet, key: key, sender: "a", recipient: "c") == nil)
    #expect(GroupCallPacket.open(packet, key: key, sender: "c", recipient: "b") == nil)
    #expect(
      GroupCallPacket.open(packet, key: Data(repeating: 8, count: 32), sender: "a", recipient: "b")
        == nil)
    #expect(GroupCallPacket.open(packet.dropLast(), key: key, sender: "a", recipient: "b") == nil)
    #expect(GroupCallPacket.open(packet + [0], key: key, sender: "a", recipient: "b") == nil)
  }

  @Test("a length field past the block is dropped even under a valid tag")
  func lengthOutOfRange() throws {
    var block = Data(count: GroupCallPacket.blockBytes)
    block[0] = 0xFF
    block[1] = 0xFF
    let aad = Data((GroupCallSecret.dcInfo + "a" + "b").utf8)
    let sealed = try AES.GCM.seal(block, using: SymmetricKey(data: key), authenticating: aad)

    #expect(GroupCallPacket.open(sealed.combined!, key: key, sender: "a", recipient: "b") == nil)
  }
}
