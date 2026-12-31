import Foundation
import NyxDomain

/// The custom keys of a wake's APNs payload (`docs/protocols/push.md`, "The push"), as far as they
/// can be read without a key: the envelope `{"v": "1", "p": …}`, and the 18-byte plaintext once `p`
/// has opened under a device push key (`DevicePushKeys.open`). The port of nyx-android's
/// `data/push/WakePayload.kt`, which reads the same two members from the FCM data map.
///
/// `p` is base64url without padding of `nonce (12 bytes) ‖ AES-256-GCM ciphertext (18 bytes) ‖ tag
/// (16 bytes)`: always 46 bytes, so always 62 characters, sealed under the registration's device
/// push key with the AAD `nyx-push/1`. The plaintext is `format` (`0x01`) ‖ `kinds` ‖ 8 bytes of
/// ring id ‖ 8 bytes: the dismiss secret of a ring (`dismissToken(of:)`), and padding whose value
/// is ignored in every other wake.
///
/// `kinds` is a bitmask: `0x01` chat, `0x08` connection. `0x02` (whistle) and `0x04` (ring) count as
/// unknown bits, so a wake that names either reads like any other wake whose kinds the app does
/// not know. `0x10` is a cancel (`cancel(of:)`). Bytes 2 to 9 hold the ring id of a ring and a
/// cancel, and zeros in a message wake.
///
/// A whistle has no push: its account is never registered with the mediator, so nothing wakes the
/// app for it; its replies are fetched over Tor while the app is open.
///
/// Pure: no key, no file, no platform call.
public enum WakePayload {
  /// The AAD every `p` is sealed with.
  public static let aad = Data("nyx-push/1".utf8)

  /// The custom key of the schema version.
  public static let versionField = "v"

  /// The custom key of the sealed payload.
  public static let payloadField = "p"

  private static let version: [UInt8] = Array("1".utf8)
  private static let encodedLength = 62
  private static let sealedLength = 46
  private static let nonceLength = 12
  private static let plaintextLength = 18
  private static let format: UInt8 = 0x01

  /// The kind of each bit this app reads, in the order their texts are shown.
  private static let kindBits: [(bit: UInt8, kind: NotificationKind)] = [
    (0x01, .chat),
    (0x08, .connection),
  ]
  private static let knownBits: UInt8 = kindBits.reduce(0) { $0 | $1.bit }

  /// What the custom keys of one push hold, read without a key.
  public enum Envelope: Sendable {
    /// Not a wake this app reads: no `v`, or a `v` other than `"1"`. The extension leaves its
    /// alert as it came.
    case notAWake

    /// A version 1 wake whose `p` is missing or not 46 bytes of base64url: it opens under no key.
    case damaged

    /// A version 1 wake with a well-formed `p`, split into its nonce and its ciphertext with the
    /// tag.
    case sealed(Sealed)
  }

  /// The nonce and the ciphertext with its tag of a well-formed `p`. Its descriptions and its
  /// mirror leave the bytes out, as Android's `toString` does.
  public struct Sealed: Sendable, CustomStringConvertible, CustomDebugStringConvertible,
    CustomReflectable
  {
    /// The 12-byte nonce.
    public let nonce: Data
    /// The 18-byte ciphertext followed by the 16-byte tag.
    public let ciphertext: Data

    public var description: String { "Sealed" }
    public var debugDescription: String { "Sealed" }
    public var customMirror: Mirror { Mirror(self, children: [:]) }
  }

  /// The custom keys of `userInfo` this payload reads, `v` and `p`, where their values are text,
  /// as every value of the payload is. Any other key or value is left out.
  public static func data(of userInfo: [AnyHashable: Any]) -> [String: String] {
    var data: [String: String] = [:]
    for field in [versionField, payloadField] {
      if let value = userInfo[field] as? String {
        data[field] = value
      }
    }
    return data
  }

  /// The envelope `data` holds. Never throws.
  public static func envelope(of data: [String: String]) -> Envelope {
    guard let versionText = data[versionField], Array(versionText.utf8) == version else {
      return .notAWake
    }
    guard let encoded = data[payloadField] else { return .damaged }
    let units = Array(encoded.utf8)
    // Every base64url character is one UTF-8 byte, so any other character makes the count or
    // the alphabet check fail, as it fails Kotlin's length or alphabet check.
    guard units.count == encodedLength, let bytes = decode(units), bytes.count == sealedLength
    else { return .damaged }
    return .sealed(
      Sealed(nonce: Data(bytes[0..<nonceLength]), ciphertext: Data(bytes[nonceLength...]))
    )
  }

  /// The kinds `plaintext` announces, in the order their texts are shown, or nil when the app
  /// cannot read it: not 18 bytes, a format other than `0x01`, no kind, or a bit it does not know.
  public static func kinds(of plaintext: Data) -> [NotificationKind]? {
    // Read in place: a copy of the plaintext would outlive the caller's zeroing of it.
    guard plaintext.count == plaintextLength, plaintext[plaintext.startIndex] == format else {
      return nil
    }
    let bits = plaintext[plaintext.startIndex + 1]
    guard bits != 0, bits & ~knownBits == 0 else { return nil }
    return kindBits.filter { bits & $0.bit != 0 }.map(\.kind)
  }

  /// The bit of a ring (`docs/protocols/calls.md`, "Mediator control plane"): a wake that carries
  /// it is a call, and nothing else is set for it. A ring comes over PushKit as a VoIP push, never
  /// as the alert the extension reads.
  public static let ringBit: UInt8 = 0x04

  /// The bit of a cancel: the caller gave up a ring this phone was woken for. The kinds under it
  /// are those already woken in this offline period, so a collapsed message wake is not lost.
  public static let cancelBit: UInt8 = 0x10

  private static let idRange = 2..<10
  private static let secretRange = 10..<18

  /// The ring id a sender that has none puts in a ring: eight zero bytes.
  public static let noRingId = "0000000000000000"

  /// What a cancel wake says: which ring it ends and the kinds woken beside it.
  public struct Cancel: Sendable, Hashable {
    /// The ring id, as lowercase hex.
    public let id: String
    /// The message kinds the wake carries beside the cancel, in the order their texts are shown.
    public let woken: [NotificationKind]
  }

  /// The id, as lowercase hex, of the ring `plaintext` announces: a format 1 payload whose kinds
  /// say `call` and nothing else. Nil for any other payload.
  public static func ringId(of plaintext: Data) -> String? {
    guard plaintext.count == plaintextLength, plaintext[plaintext.startIndex] == format,
      plaintext[plaintext.startIndex + 1] == ringBit
    else { return nil }
    return hex(plaintext, idRange)
  }

  /// What dismisses the ring `plaintext` announces (`docs/protocols/calls.md`, "Ring dismiss"):
  /// its id and secret, bytes 2 to 17. Nil for any other payload, and for a secret of zeros, which
  /// a mediator that takes no dismiss of this ring puts there.
  public static func dismissToken(of plaintext: Data) -> DismissToken? {
    guard ringId(of: plaintext) != nil else { return nil }
    let bytes = plaintext.dropFirst(idRange.lowerBound).prefix(DismissToken.length)
    guard bytes.suffix(secretRange.count).contains(where: { $0 != 0 }) else { return nil }
    return DismissToken(bytes)
  }

  /// The cancel `plaintext` announces: a format 1 payload with the cancel bit and no bit this app
  /// does not know. Nil for any other payload.
  public static func cancel(of plaintext: Data) -> Cancel? {
    guard plaintext.count == plaintextLength, plaintext[plaintext.startIndex] == format else {
      return nil
    }
    let bits = plaintext[plaintext.startIndex + 1]
    guard bits & cancelBit != 0, bits & ~(knownBits | cancelBit) == 0 else { return nil }
    let id = hex(plaintext, idRange)
    guard id != noRingId else { return nil }
    return Cancel(
      id: id, woken: kindBits.filter { bits & $0.bit != 0 }.map(\.kind))
  }

  private static func hex(_ plaintext: Data, _ range: Range<Int>) -> String {
    plaintext[(plaintext.startIndex + range.lowerBound)..<(plaintext.startIndex + range.upperBound)]
      .map { String(format: "%02x", $0) }.joined()
  }

  /// The bytes of base64url `units` without padding, decoded as `java.util.Base64.getUrlDecoder()`
  /// decodes them, or nil when a unit is outside the alphabet or a single character is left over.
  /// Like Java's decoder, it ignores the unused low bits of the last character, where
  /// `Base64Url.decode` refuses them.
  private static func decode(_ units: [UInt8]) -> [UInt8]? {
    var bytes: [UInt8] = []
    bytes.reserveCapacity(units.count * 3 / 4)
    var bits: UInt32 = 0
    var count = 0
    for unit in units {
      guard let value = sextet(unit) else { return nil }
      bits = bits << 6 | UInt32(value)
      count += 6
      if count >= 8 {
        count -= 8
        bytes.append(UInt8(truncatingIfNeeded: bits >> UInt32(count)))
        bits &= (1 << UInt32(count)) - 1
      }
    }
    // One character left over carries no whole byte, which Java refuses.
    guard count != 6 else { return nil }
    return bytes
  }

  /// The six bits of a base64url character, or nil for any other byte.
  private static func sextet(_ unit: UInt8) -> UInt8? {
    switch unit {
    case UInt8(ascii: "A")...UInt8(ascii: "Z"): unit - UInt8(ascii: "A")
    case UInt8(ascii: "a")...UInt8(ascii: "z"): unit - UInt8(ascii: "a") + 26
    case UInt8(ascii: "0")...UInt8(ascii: "9"): unit - UInt8(ascii: "0") + 52
    case UInt8(ascii: "-"): 62
    case UInt8(ascii: "_"): 63
    default: nil
    }
  }
}
