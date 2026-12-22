import Foundation
import NyxFoundation

/// The invite link: an https link whose fragment is the QR payload, base64url without padding,
/// `https://invite.nyxchat.co/i#<payload>`. The port of nyx-android's `InviteLinkCodec`, which
/// takes the link as `java.net.URI` reads it and `java.util.Base64.getUrlDecoder()` decodes the
/// fragment.
///
/// The payload is the exact string the QR code carries, so a link, an image and the camera all end
/// in the one scan flow and its one validator. The payload sits in the fragment on purpose: it is
/// never sent to the host, so the server that serves the install page never sees an invite.
///
/// A query string is ignored (a messenger or a share sheet may append tracking parameters); only
/// the fragment carries anything. `decode(_:)` is the front of a link opened from outside the app
/// and reads attacker-chosen text: it bounds its input, returns nil for anything that is not
/// exactly an invite link, and never throws or logs the input.
public enum InviteLinkCodec {
  /// The host that serves the install page and, once the app has a team, the
  /// `apple-app-site-association` file. One place, so it can move.
  public static let inviteHost = "invite.nyxchat.co"

  public static let invitePath = "/i"

  /// The longest fragment taken. A real invite, with the keys and the kem fingerprint, is about 900
  /// characters.
  public static let maxFragmentLength = 4096

  private static let scheme = "https"
  private static let maxLength = 256 + maxFragmentLength

  /// The link for `qrJson`, the string a QR code of the same invite holds.
  public static func encode(_ qrJson: String) -> String {
    "\(scheme)://\(inviteHost)\(invitePath)#\(Base64Url.encode(Data(qrJson.utf8)))"
  }

  /// The QR payload inside `uri`, or nil when `uri` is not an invite link: not exactly
  /// `https://invite.nyxchat.co/i`, with a port or a user, without a fragment of the 4096
  /// characters at most, not base64url, or not a JSON object with the string members `did`,
  /// `nonce` and `name`.
  ///
  /// The bytes are read as UTF-8 with a replacement character for each malformed sequence. The
  /// JDK's decoder gives one character for a surrogate's three bytes where this gives three, which
  /// only changes how many replacement characters a malformed name holds.
  public static func decode(_ uri: String) -> String? {
    let units = Array(uri.utf16)
    guard units.count <= maxLength, let fragment = fragment(of: units) else { return nil }
    guard !fragment.isEmpty, fragment.count <= maxFragmentLength,
      let bytes = Base64Url.decodeLeniently(String(decoding: fragment, as: UTF16.self))
    else { return nil }
    let json = String(decoding: bytes, as: UTF8.self)
    return hasInviteFields(json) ? json : nil
  }

  private static func hasInviteFields(_ json: String) -> Bool {
    guard let object = try? JSONObject(parsing: json) else { return false }
    return requiredFields.allSatisfy { object.opt($0)?.stringValue != nil }
  }

  private static let requiredFields = ["did", "nonce", "name"]

  // MARK: - java.net.URI

  /// The raw fragment of `units` when `java.net.URI` reads them as `https://invite.nyxchat.co/i`,
  /// with a query or none and a fragment, and nil where it throws or reads anything else.
  ///
  /// `URI` takes the text up to the first `:` as the scheme, the text after `//` up to the first
  /// `/`, `?` or `#` as the authority, then the path up to `?` or `#`, the query up to `#`, and the
  /// rest as the fragment. Only an authority of exactly the host, with an empty port or none, a
  /// path of exactly `/i` and a query of legal characters are taken; the fragment's own
  /// characters are the base64 decoder's to refuse, which takes the URI's legal ones as a subset
  /// of its own.
  private static func fragment(of units: [UInt16]) -> ArraySlice<UInt16>? {
    var rest = units[...]
    guard rest.consume("\(scheme)://") else { return nil }
    let authorityEnd = rest.firstIndex { $0 == slash || $0 == question || $0 == fragmentStart }
    let authority = rest[rest.startIndex..<(authorityEnd ?? rest.endIndex)]
    guard
      authority.elementsEqual(inviteHost.utf16) || authority.elementsEqual("\(inviteHost):".utf16)
    else { return nil }
    rest = rest[(authorityEnd ?? rest.endIndex)...]

    guard rest.consume(invitePath) else { return nil }
    if rest.first == question {
      rest = rest.dropFirst()
      let queryEnd = rest.firstIndex(of: fragmentStart) ?? rest.endIndex
      guard isLegalUri(rest[rest.startIndex..<queryEnd]) else { return nil }
      rest = rest[queryEnd...]
    }
    guard rest.first == fragmentStart else { return nil }
    return rest.dropFirst()
  }

  private static let slash: UInt16 = 0x2F  // /
  private static let question: UInt16 = 0x3F  // ?
  private static let fragmentStart: UInt16 = 0x23  // #

  /// Whether every character of `part` is one `URI` takes in a query: a reserved or unreserved
  /// ASCII character, an escape (`%` and two hex digits), or a visible non-ASCII character, one
  /// that is neither a control nor a space, line or paragraph separator.
  private static func isLegalUri(_ part: ArraySlice<UInt16>) -> Bool {
    var index = part.startIndex
    while index < part.endIndex {
      let unit = part[index]
      index += 1
      switch unit {
      case 0x25:  // %
        guard index + 1 < part.endIndex, isHex(part[index]), isHex(part[index + 1]) else {
          return false
        }
        index += 2
      case 0x30...0x39, 0x41...0x5A, 0x61...0x7A: continue
      case 0x80...0xFFFF where isVisible(unit): continue
      default:
        guard legalPunctuation.contains(unit) else { return false }
      }
    }
    return true
  }

  /// `;/?:@&=+$,[]` and `-_.!~*'()`.
  private static let legalPunctuation = Set(";/?:@&=+$,[]-_.!~*'()".utf16)

  private static func isHex(_ unit: UInt16) -> Bool {
    switch unit {
    case 0x30...0x39, 0x41...0x46, 0x61...0x66: true
    default: false
    }
  }

  /// `c > 128 && !Character.isSpaceChar(c) && !Character.isISOControl(c)`: the space, line and
  /// paragraph separators below U+10000 are the ones listed.
  private static func isVisible(_ unit: UInt16) -> Bool {
    switch unit {
    case 0x80...0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000: false
    default: true
    }
  }
}

extension ArraySlice<UInt16> {
  /// Drops `prefix` from the front and returns true when the slice starts with it.
  fileprivate mutating func consume(_ prefix: String) -> Bool {
    let units = Array(prefix.utf16)
    guard starts(with: units) else { return false }
    self = dropFirst(units.count)
    return true
  }
}
