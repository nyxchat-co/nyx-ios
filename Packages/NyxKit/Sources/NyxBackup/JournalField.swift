import Foundation

/// One field of a restore-journal line, spelled as `java.net.URLEncoder` and `URLDecoder` spell it
/// (UTF-8): a space is `+`, the letters, digits and `.-*_` stand as they are and every other byte is
/// `%XX`. A navia or settings key comes from the archive and may hold a tab or a line break, which
/// must stay one field of one line.
enum JournalField {
  private static let hexDigits = Array("0123456789ABCDEF".utf8)

  /// `URLEncoder.encode(value, "UTF-8")`.
  static func encode(_ value: String) -> String {
    var result = ""
    for byte in value.utf8 {
      switch byte {
      case UInt8(ascii: "a")...UInt8(ascii: "z"), UInt8(ascii: "A")...UInt8(ascii: "Z"),
        UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "."), UInt8(ascii: "-"),
        UInt8(ascii: "*"), UInt8(ascii: "_"):
        result.unicodeScalars.append(Unicode.Scalar(byte))
      case UInt8(ascii: " "):
        result += "+"
      default:
        result += "%"
        result.unicodeScalars.append(Unicode.Scalar(hexDigits[Int(byte >> 4)]))
        result.unicodeScalars.append(Unicode.Scalar(hexDigits[Int(byte & 0x0F)]))
      }
    }
    return result
  }

  /// `URLDecoder.decode(value, "UTF-8")`, or nil where it throws: a `%` that is not followed by two
  /// hex digits, as a line cut short by a crash ends.
  static func decode(_ value: String) -> String? {
    let bytes = Array(value.utf8)
    var decoded: [UInt8] = []
    var index = 0
    while index < bytes.count {
      switch bytes[index] {
      case UInt8(ascii: "+"):
        decoded.append(UInt8(ascii: " "))
        index += 1
      case UInt8(ascii: "%"):
        guard index + 2 < bytes.count,
          let high = hexValue(bytes[index + 1]), let low = hexValue(bytes[index + 2])
        else { return nil }
        decoded.append(UInt8(high << 4 | low))
        index += 3
      default:
        decoded.append(bytes[index])
        index += 1
      }
    }
    return String(decoding: decoded, as: UTF8.self)
  }

  private static func hexValue(_ byte: UInt8) -> Int? {
    switch byte {
    case UInt8(ascii: "0")...UInt8(ascii: "9"): return Int(byte - UInt8(ascii: "0"))
    case UInt8(ascii: "a")...UInt8(ascii: "f"): return Int(byte - UInt8(ascii: "a")) + 10
    case UInt8(ascii: "A")...UInt8(ascii: "F"): return Int(byte - UInt8(ascii: "A")) + 10
    default: return nil
    }
  }
}
