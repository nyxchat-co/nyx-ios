import Foundation

/// The standard-alphabet base64 of `java.util.Base64`, `Base64.getEncoder()` and
/// `Base64.getDecoder()`, which nyx-android's `LinkPreviewCodec` writes and reads a thumbnail with.
///
/// The encoder writes the standard alphabet with padding and no line breaks. The decoder is the
/// JDK's basic one, not a strict RFC 4648 reader and not `Data(base64Encoded:)`: only the 64
/// characters of the alphabet are accepted (a line break, a space or `-` fails), padding is
/// optional (a last group of two or three characters decodes with or without its `==` or `=`),
/// once a `=` is read the group must end with exactly the padding it takes and nothing may follow,
/// the unused low bits of the last character are ignored, and a single character left over, a `=`
/// that starts a group and any other character fail.
public enum JavaBase64 {
  /// `bytes` as base64 with padding and no line breaks.
  public static func encode(_ bytes: some DataProtocol) -> String {
    Data(bytes).base64EncodedString()
  }

  /// The bytes `text` encodes as `Base64.getDecoder().decode(text)` reads it, or nil where that
  /// throws `IllegalArgumentException`.
  public static func decode(_ text: String) -> [UInt8]? {
    let units = Array(text.utf16)
    guard !units.isEmpty else { return [] }
    // `decodedOutLength` refuses a single character before anything is decoded.
    guard units.count >= 2 else { return nil }

    var bytes: [UInt8] = []
    bytes.reserveCapacity(units.count / 4 * 3 + 3)
    var bits: UInt32 = 0
    var shift = 18
    var index = 0
    while index < units.count {
      let unit = units[index]
      index += 1
      if unit == 0x3D {  // =
        // A `=` that starts a group, or `xx=` without its second `=`.
        if shift == 18 { return nil }
        if shift == 6 {
          guard index < units.count, units[index] == 0x3D else { return nil }
          index += 1
        }
        break
      }
      guard let value = alphabetValue(unit) else { return nil }
      bits |= value << shift
      shift -= 6
      if shift < 0 {
        bytes.append(UInt8(truncatingIfNeeded: bits >> 16))
        bytes.append(UInt8(truncatingIfNeeded: bits >> 8))
        bytes.append(UInt8(truncatingIfNeeded: bits))
        shift = 18
        bits = 0
      }
    }
    switch shift {
    case 6:
      bytes.append(UInt8(truncatingIfNeeded: bits >> 16))
    case 0:
      bytes.append(UInt8(truncatingIfNeeded: bits >> 16))
      bytes.append(UInt8(truncatingIfNeeded: bits >> 8))
    case 12:
      // One character left over, which encodes no whole byte.
      return nil
    default:
      break
    }
    // Nothing may follow the padding.
    return index == units.count ? bytes : nil
  }

  /// The value of a character of the standard alphabet, or nil for any other code unit.
  private static func alphabetValue(_ unit: UInt16) -> UInt32? {
    switch unit {
    case 0x41...0x5A: UInt32(unit - 0x41)  // A-Z
    case 0x61...0x7A: UInt32(unit - 0x61) + 26  // a-z
    case 0x30...0x39: UInt32(unit - 0x30) + 52  // 0-9
    case 0x2B: 62  // +
    case 0x2F: 63  // /
    default: nil
    }
  }
}
