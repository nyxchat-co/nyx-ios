import Foundation

/// Base64url without padding (RFC 4648 §5), the encoding of every binary member of an attachment
/// descriptor: the port of nyx-android's `data/attachments/Base64Url.kt`.
///
/// Decoding is strict: only the 64 URL-safe characters, no padding, and only the canonical
/// spelling, where the unused low bits of the last character are zero. Two different strings
/// therefore never decode to the same bytes, which matches the Rust `base64` crate's default that
/// the gateway decodes with.
public enum Base64Url {
  /// `bytes` as unpadded base64url.
  public static func encode(_ bytes: some DataProtocol) -> String {
    var text = Data(bytes).base64EncodedString()
    text.removeAll { $0 == "=" }
    return String(
      text.map { character in
        switch character {
        case "+": "-"
        case "/": "_"
        default: character
        }
      }
    )
  }

  /// The bytes `text` encodes, or nil when it is not canonical unpadded base64url.
  public static func decode(_ text: String) -> Data? {
    let units = Array(text.utf8)
    // A length of 4k + 1 leaves a character that encodes no whole byte.
    guard units.count % 4 != 1, units.allSatisfy(isAlphabet) else { return nil }
    var standard = String(
      decoding: units.map { unit in
        switch unit {
        case UInt8(ascii: "-"): UInt8(ascii: "+")
        case UInt8(ascii: "_"): UInt8(ascii: "/")
        default: unit
        }
      },
      as: UTF8.self
    )
    standard += String(repeating: "=", count: (4 - units.count % 4) % 4)
    guard let bytes = Data(base64Encoded: standard), encode(bytes) == text else { return nil }
    return bytes
  }

  /// `decode(_:)`, and only when the result is exactly `length` bytes.
  public static func decode(_ text: String, length: Int) -> Data? {
    guard let bytes = decode(text), bytes.count == length else { return nil }
    return bytes
  }

  /// The bytes `text` encodes as the JDK's decoder reads it, `Base64.getUrlDecoder().decode(text)`
  /// on Android, or nil where that throws `IllegalArgumentException`: the call nyx-android's
  /// `Ed25519Verifier` and `DirectoryTrustAnchors` decode with, where `decode(_:)` is its strict
  /// `Base64Url`.
  ///
  /// The alphabet is the same 64 URL-safe characters, but padding is optional: a last group of two
  /// or three characters decodes with or without its `==` or `=`, and once a `=` is read the group
  /// must end with exactly the padding it takes and nothing may follow. The unused low bits of the
  /// last character are ignored, so `Zh` decodes as `Zg` does. A single character, a `=` that
  /// starts a group, and any character outside the alphabet fail.
  public static func decodeLeniently(_ text: String) -> Data? {
    let units = Array(text.utf16)
    guard !units.isEmpty else { return Data() }
    // `decodedOutLength` refuses a single character before anything is decoded.
    guard units.count >= 2 else { return nil }

    var bytes = Data()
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
      guard let value = urlSafeValue(unit) else { return nil }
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

  /// The value of a URL-safe base64 character, or nil for any other code unit.
  private static func urlSafeValue(_ unit: UInt16) -> UInt32? {
    switch unit {
    case 0x41...0x5A: UInt32(unit - 0x41)  // A-Z
    case 0x61...0x7A: UInt32(unit - 0x61) + 26  // a-z
    case 0x30...0x39: UInt32(unit - 0x30) + 52  // 0-9
    case 0x2D: 62  // -
    case 0x5F: 63  // _
    default: nil
    }
  }

  private static func isAlphabet(_ unit: UInt8) -> Bool {
    switch unit {
    case UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "a")...UInt8(ascii: "z"),
      UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "_"), UInt8(ascii: "-"):
      true
    default: false
    }
  }
}
