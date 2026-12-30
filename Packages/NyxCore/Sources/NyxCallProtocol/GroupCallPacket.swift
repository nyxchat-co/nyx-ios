import CryptoKit
import Foundation

/// The one shape of everything a participant puts on the SFU's data channel
/// (`docs/protocols/group-calls.md`, "Data channel"):
/// `nonce(12) || AES-256-GCM(dc_key, nonce, aad, block)`, always `size` bytes. `block` is
/// `u16be(len) || body || zeros`. A cover packet has an empty body, so the SFU cannot tell a key
/// message from padding, nor which pairs have a session.
///
/// The AAD is the `dc_key` info string followed by the sender's and the recipient's pid, so a
/// packet replayed to another recipient or under another sender's name does not open.
public enum GroupCallPacket {
  public static let size = 2048
  static let nonceBytes = 12
  static let tagBytes = 16
  static let blockBytes = size - nonceBytes - tagBytes
  static let lengthBytes = 2
  /// The longest body a packet carries.
  public static let maxBody = blockBytes - lengthBytes

  /// A packet carrying `body`, or a cover when `body` is empty. Nil when the body does not fit.
  public static func seal(
    _ body: Data = Data(), key: Data, sender: String, recipient: String,
    nonce: Data? = nil
  ) -> Data? {
    let nonce =
      nonce ?? SymmetricKey(size: .bits128).withUnsafeBytes { Data($0.prefix(nonceBytes)) }
    guard body.count <= maxBody, let nonce = try? AES.GCM.Nonce(data: nonce) else { return nil }
    var block = Data([UInt8(body.count >> 8), UInt8(body.count & 0xFF)]) + body
    block += Data(count: blockBytes - block.count)
    let sealed = try? AES.GCM.seal(
      block, using: SymmetricKey(data: key), nonce: nonce,
      authenticating: aad(sender: sender, recipient: recipient))
    return sealed?.combined
  }

  /// The body of `packet` (empty for a cover), or nil for a packet of another size, one that does
  /// not open under `key` for this sender and recipient, or one whose length field is out of range.
  public static func open(_ packet: Data, key: Data, sender: String, recipient: String) -> Data? {
    guard packet.count == size,
      let box = try? AES.GCM.SealedBox(combined: packet),
      let block = try? AES.GCM.open(
        box, using: SymmetricKey(data: key),
        authenticating: aad(sender: sender, recipient: recipient)),
      block.count == blockBytes
    else { return nil }
    let bytes = [UInt8](block)
    let length = Int(bytes[0]) << 8 | Int(bytes[1])
    guard length <= maxBody else { return nil }
    return Data(bytes[lengthBytes..<(lengthBytes + length)])
  }

  private static func aad(sender: String, recipient: String) -> Data {
    Data((GroupCallSecret.dcInfo + sender + recipient).utf8)
  }
}
