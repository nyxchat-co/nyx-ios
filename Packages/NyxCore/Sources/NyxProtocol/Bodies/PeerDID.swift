/// Syntax check for `did:peer:2` strings that arrive from the network
/// (`docs/protocols/whistles.md`, "Handshake messages").
///
/// A `did:peer:2` is a list of dot-separated, purpose-prefixed elements. The key elements (`V`
/// authentication, `E` key agreement, `A` assertion) are `z` plus a base58btc multikey; the
/// service element (`S`) is base64url of an abbreviated service document and carries no `z`. A DID
/// with no key-agreement (`E`) element cannot receive encrypted messages, so it is not accepted
/// either.
///
/// A scan over the UTF-8 bytes, like `MessageIdRule`, not a regular expression: a regex's `$`
/// matches before a trailing newline and Swift's `Regex` matches by grapheme. A DID that passes is
/// ASCII only, so its byte count is Android's `String.length`; one that is not ASCII fails either
/// way.
public enum PeerDID {
  /// The longest DID the gateway and the receipt holder take, in characters.
  public static let maxCharacters = 2_048

  private static let prefix = Array("did:peer:2".utf8)
  private static let dot = UInt8(ascii: ".")

  /// Whether `did` is at most 2048 characters of `did:peer:2`, with one or more elements and at
  /// least one key-agreement (`E`) element.
  public static func isWellFormed(_ did: String) -> Bool {
    let bytes = did.utf8
    guard bytes.count <= maxCharacters, bytes.starts(with: prefix) else { return false }
    var index = bytes.index(bytes.startIndex, offsetBy: prefix.count)
    var elements = 0
    var hasKeyAgreement = false
    while index != bytes.endIndex {
      guard bytes[index] == dot else { return false }
      index = bytes.index(after: index)
      guard index != bytes.endIndex else { return false }
      let purpose = bytes[index]
      index = bytes.index(after: index)
      let isKey: Bool
      switch purpose {
      case UInt8(ascii: "V"), UInt8(ascii: "A"):
        isKey = true
      case UInt8(ascii: "E"):
        isKey = true
        hasKeyAgreement = true
      case UInt8(ascii: "S"):
        isKey = false
      default:
        return false
      }
      if isKey {
        guard index != bytes.endIndex, bytes[index] == UInt8(ascii: "z") else { return false }
        index = bytes.index(after: index)
      }
      var length = 0
      while index != bytes.endIndex, bytes[index] != dot {
        guard isKey ? isBase58(bytes[index]) : isBase64URL(bytes[index]) else { return false }
        index = bytes.index(after: index)
        length += 1
      }
      guard length > 0 else { return false }
      elements += 1
    }
    return elements > 0 && hasKeyAgreement
  }

  /// `1-9A-HJ-NP-Za-km-z`: base58btc, without `0`, `O`, `I` and `l`.
  private static func isBase58(_ byte: UInt8) -> Bool {
    switch byte {
    case UInt8(ascii: "1")...UInt8(ascii: "9"), UInt8(ascii: "A")...UInt8(ascii: "H"),
      UInt8(ascii: "J")...UInt8(ascii: "N"), UInt8(ascii: "P")...UInt8(ascii: "Z"),
      UInt8(ascii: "a")...UInt8(ascii: "k"), UInt8(ascii: "m")...UInt8(ascii: "z"):
      return true
    default:
      return false
    }
  }

  /// `A-Za-z0-9_-`: base64url without padding.
  private static func isBase64URL(_ byte: UInt8) -> Bool {
    switch byte {
    case UInt8(ascii: "A")...UInt8(ascii: "Z"), UInt8(ascii: "a")...UInt8(ascii: "z"),
      UInt8(ascii: "0")...UInt8(ascii: "9"), UInt8(ascii: "_"), UInt8(ascii: "-"):
      return true
    default:
      return false
    }
  }
}
