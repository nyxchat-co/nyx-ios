import CryptoKit

/// The key of the inbound journal (`inbox_journal.frame_digest`) and of `UnpackAttempts`: the
/// SHA-256 of an inbound frame as the mediator stored it, in lower-case hex.
///
/// It is taken over `MediatorEnvelope.Inbound.redeliveryKey`, the encrypted frame before the unpack
/// without the `delivery_id` the mediator mints afresh for every delivery, so every delivery of one
/// stored frame has the same digest, and the frame's plaintext never enters it.
enum FrameDigest {
  /// The digest of `redeliveryKey`, 64 hex characters.
  static func of(_ redeliveryKey: String) -> String {
    let hexDigits = Array("0123456789abcdef".utf8)
    var hex: [UInt8] = []
    hex.reserveCapacity(64)
    for byte in SHA256.hash(data: Array(redeliveryKey.utf8)) {
      hex.append(hexDigits[Int(byte >> 4)])
      hex.append(hexDigits[Int(byte & 0x0f)])
    }
    return String(decoding: hex, as: UTF8.self)
  }
}
