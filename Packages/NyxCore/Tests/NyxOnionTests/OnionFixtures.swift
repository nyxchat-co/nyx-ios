import NyxFixtures

@testable import NyxOnion

extension OnionFixtures {
  /// A version 3 address of `key`, made as the Tor specification says (rend-spec-v3 section 6),
  /// with the checksum from `Sha3256`. `version` other than 3 makes an address no one accepts.
  static func address(of key: [UInt8], version: UInt8 = 3) -> String {
    let checksum = Sha3256.digest(Array(".onion checksum".utf8) + key + [version]).prefix(2)
    let bytes = key + checksum + [version]
    let alphabet = Array("abcdefghijklmnopqrstuvwxyz234567")
    var out = ""
    var buffer: UInt32 = 0
    var bits = 0
    for byte in bytes {
      buffer = (buffer << 8) | UInt32(byte)
      bits += 8
      while bits >= 5 {
        bits -= 5
        out.append(alphabet[Int((buffer >> UInt32(bits)) & 31)])
      }
      buffer &= (1 << UInt32(bits)) - 1
    }
    return out + ".onion"
  }
}

extension [UInt8] {
  var hex: String { map { String(format: "%02x", $0) }.joined() }
}
