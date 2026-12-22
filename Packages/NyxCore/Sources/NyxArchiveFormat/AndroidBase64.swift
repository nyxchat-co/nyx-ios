/// `android.util.Base64` with `NO_WRAP`, the form the rows record holds a BLOB in.
///
/// The decoder is Android's, not a strict RFC 4648 one: a byte outside the alphabet is skipped,
/// padding is optional (a last group of two or three characters is read as it is), and `=` is an
/// error wherever the alphabet's grammar has no place for it. The encoder writes the standard
/// alphabet with padding and no line breaks.
enum AndroidBase64 {
  private static let alphabet = Array(
    "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".utf8)

  /// Index in the alphabet per byte; -1 for a byte outside it, -2 for `=`.
  private static let decodeTable: [Int8] = {
    var table = [Int8](repeating: -1, count: 256)
    for (index, byte) in alphabet.enumerated() { table[Int(byte)] = Int8(index) }
    table[Int(UInt8(ascii: "="))] = -2
    return table
  }()

  /// `Base64.encodeToString(bytes, NO_WRAP)`.
  static func encode(_ bytes: [UInt8]) -> String {
    var out: [UInt8] = []
    out.reserveCapacity((bytes.count + 2) / 3 * 4)
    var index = 0
    while index + 2 < bytes.count {
      let group = Int(bytes[index]) << 16 | Int(bytes[index + 1]) << 8 | Int(bytes[index + 2])
      for shift in stride(from: 18, through: 0, by: -6) {
        out.append(alphabet[group >> shift & 63])
      }
      index += 3
    }
    switch bytes.count - index {
    case 1:
      let group = Int(bytes[index]) << 16
      out += [alphabet[group >> 18 & 63], alphabet[group >> 12 & 63], 61, 61]
    case 2:
      let group = Int(bytes[index]) << 16 | Int(bytes[index + 1]) << 8
      out += [
        alphabet[group >> 18 & 63], alphabet[group >> 12 & 63], alphabet[group >> 6 & 63], 61,
      ]
    default:
      break
    }
    return String(decoding: out, as: UTF8.self)
  }

  /// `Base64.decode(text, NO_WRAP)`, or nil where Android throws `IllegalArgumentException`.
  static func decode(_ text: String) -> [UInt8]? {
    var out: [UInt8] = []
    var state = 0
    var value = 0
    for byte in text.utf8 {
      let digit = Int(decodeTable[Int(byte)])
      switch state {
      case 0:
        if digit >= 0 {
          value = digit
          state = 1
        } else if digit != -1 {
          return nil
        }
      case 1:
        if digit >= 0 {
          value = value << 6 | digit
          state = 2
        } else if digit != -1 {
          return nil
        }
      case 2:
        if digit >= 0 {
          value = value << 6 | digit
          state = 3
        } else if digit == -2 {
          out.append(UInt8(truncatingIfNeeded: value >> 4))
          state = 4
        } else if digit != -1 {
          return nil
        }
      case 3:
        if digit >= 0 {
          value = value << 6 | digit
          out += [
            UInt8(truncatingIfNeeded: value >> 16), UInt8(truncatingIfNeeded: value >> 8),
            UInt8(truncatingIfNeeded: value),
          ]
          state = 0
        } else if digit == -2 {
          out += [UInt8(truncatingIfNeeded: value >> 10), UInt8(truncatingIfNeeded: value >> 2)]
          state = 5
        } else if digit != -1 {
          return nil
        }
      case 4:
        if digit == -2 {
          state = 5
        } else if digit != -1 {
          return nil
        }
      default:
        if digit != -1 { return nil }
      }
    }
    switch state {
    case 0, 5:
      return out
    case 2:
      out.append(UInt8(truncatingIfNeeded: value >> 4))
      return out
    case 3:
      out += [UInt8(truncatingIfNeeded: value >> 10), UInt8(truncatingIfNeeded: value >> 2)]
      return out
    default:
      return nil
    }
  }
}
