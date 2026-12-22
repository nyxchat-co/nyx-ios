import Foundation
import NyxFoundation

/// What a verification link names: the fingerprint of the DID of the device that made it, and that
/// of the DID it was made for (`ContactFingerprint.fp`). The link holds no DID and no nonce, so it
/// connects nothing and means nothing to anyone outside the chat it belongs to.
///
/// The description names the type only: the fingerprints are those of the DIDs of a chat.
public struct VerifyLink: Sendable, Hashable, CustomStringConvertible {
  public let sender: [UInt8]
  public let receiver: [UInt8]

  public init(sender: [UInt8], receiver: [UInt8]) {
    self.sender = sender
    self.receiver = receiver
  }

  public var description: String { "VerifyLink" }
}

/// The verification link, `https://<invite host>/v#<payload>`, with the payload of
/// `ContactFingerprint.linkPayload(mine:theirs:)`: version `0x01`, then the sender's fingerprint,
/// then the recipient's. The payload sits in the fragment, so the host that serves the page never
/// sees it.
///
/// `decode(_:)` reads text a stranger chose: it takes one exact host and path and a payload of
/// exactly the right size, returns nil for anything else, and never throws or logs the input.
public enum VerifyLinkCodec {
  public static let verifyPath = "/v"

  /// A payload is 1 + 2 * 32 bytes, 87 characters; the bound leaves room for nothing else.
  private static let maxFragmentLength = 96
  private static let maxLength = 256 + maxFragmentLength
  private static let scheme = "https"
  private static let version: UInt8 = 0x01
  private static let payloadBytes = 1 + 2 * ContactFingerprint.fpBytes

  /// The link `mine` sends to `theirs`, both pairwise DIDs of one chat.
  public static func encode(mine: String, theirs: String) -> String {
    let payload = ContactFingerprint.linkPayload(mine: mine, theirs: theirs)
    return "\(scheme)://\(InviteLinkCodec.inviteHost)\(verifyPath)#\(payload)"
  }

  /// Whether `text` holds a verification link as one of its words. Sharing one into Nyx is
  /// refused: a link only verifies from the outside channel it was sent over, and one passed on
  /// through a Nyx chat would say nothing about who sent it.
  ///
  /// Words are split at the whitespace of Java's `\s`.
  public static func appearsIn(_ text: String) -> Bool {
    guard text.contains("\(verifyPath)#") else { return false }
    let javaSpace: Set<Unicode.Scalar> = [" ", "\t", "\n", "\u{0B}", "\u{0C}", "\r"]
    // A character is a separator when only whitespace makes it up, so "\r\n" is one
    let words = text.split(whereSeparator: { $0.unicodeScalars.allSatisfy(javaSpace.contains) })
    return words.contains { word in
      decode(String(trimmed(word))) != nil
    }
  }

  /// `word` without the characters a sentence puts around a link, at either end.
  private static func trimmed(_ word: Substring) -> Substring {
    let wrapping: Set<Character> = ["<", ">", "(", ")", ".", ",", ";"]
    var word = word
    while let first = word.first, wrapping.contains(first) { word.removeFirst() }
    while let last = word.last, wrapping.contains(last) { word.removeLast() }
    return word
  }

  /// Whether opening `uri` would reach Nyx's own verification page, whatever its spelling or
  /// payload: the scheme and host are compared without regard to case, as the system does when it
  /// picks the app for a link. Nothing opened from inside a chat may do that. An address that
  /// cannot be parsed and names the host counts as a yes.
  public static func pointsAtVerification(_ uri: String) -> Bool {
    let text = AndroidText.trim(uri)
    guard let parts = Parts(text) else {
      return text.range(of: InviteLinkCodec.inviteHost, options: .caseInsensitive) != nil
    }
    let web = ["https", "http"].contains(parts.scheme.lowercased())
    return web && parts.host.lowercased() == InviteLinkCodec.inviteHost && parts.path == verifyPath
  }

  /// The fingerprints inside `uri`, or nil when it is not a verification link.
  public static func decode(_ uri: String) -> VerifyLink? {
    guard uri.utf16.count <= maxLength, let parts = Parts(uri), parts.scheme == scheme,
      parts.host == InviteLinkCodec.inviteHost, parts.port == nil, parts.userInfo == nil,
      parts.query == nil,
      parts.path == verifyPath, let fragment = parts.fragment,
      !fragment.isEmpty, fragment.utf16.count <= maxFragmentLength,
      let bytes = Base64Url.decode(fragment, length: payloadBytes).map(Array.init),
      bytes[0] == version
    else { return nil }
    let fpBytes = ContactFingerprint.fpBytes
    return VerifyLink(
      sender: Array(bytes[1..<(1 + fpBytes)]), receiver: Array(bytes[(1 + fpBytes)...]))
  }

  /// The parts of a hierarchical URI, as `java.net.URI` splits it. Nil where `URI` throws, which
  /// here is a character it never takes (a space, a control character, one of `"<>\^`{|}`) or a
  /// `%` that is not an escape.
  private struct Parts {
    var scheme = ""
    var userInfo: String?
    var host = ""
    var port: String?
    var path = ""
    var query: String?
    var fragment: String?

    init?(_ text: String) {
      guard text.unicodeScalars.allSatisfy(Self.isLegal), Self.escapesAreComplete(text) else {
        return nil
      }
      var rest = Substring(text)
      if let colon = rest.firstIndex(of: ":"), Self.isScheme(rest[..<colon]) {
        scheme = String(rest[..<colon])
        rest = rest[rest.index(after: colon)...]
      }
      if let hash = rest.firstIndex(of: "#") {
        fragment = String(rest[rest.index(after: hash)...])
        rest = rest[..<hash]
      }
      if let question = rest.firstIndex(of: "?") {
        query = String(rest[rest.index(after: question)...])
        rest = rest[..<question]
      }
      guard rest.hasPrefix("//") else {
        path = String(rest)
        return
      }
      rest = rest.dropFirst(2)
      let authorityEnd = rest.firstIndex(of: "/") ?? rest.endIndex
      var authority = rest[..<authorityEnd]
      path = String(rest[authorityEnd...])
      if let at = authority.lastIndex(of: "@") {
        userInfo = String(authority[..<at])
        authority = authority[authority.index(after: at)...]
      }
      // An empty port, `host:`, is no port to `URI`
      if let colon = authority.lastIndex(of: ":") {
        let digits = authority[authority.index(after: colon)...]
        if digits.allSatisfy({ $0.isASCII && $0.isNumber }) {
          port = digits.isEmpty ? nil : String(digits)
          authority = authority[..<colon]
        }
      }
      host = String(authority)
    }

    private static func isLegal(_ scalar: Unicode.Scalar) -> Bool {
      if scalar.value <= 0x20 || scalar.value == 0x7F { return false }
      return !"\"<>\\^`{|}".unicodeScalars.contains(scalar)
    }

    private static func escapesAreComplete(_ text: String) -> Bool {
      let units = Array(text.utf8)
      for (index, unit) in units.enumerated() where unit == UInt8(ascii: "%") {
        guard index + 2 < units.count, units[index + 1].isHexDigit, units[index + 2].isHexDigit
        else { return false }
      }
      return true
    }

    private static func isScheme(_ text: Substring) -> Bool {
      guard let first = text.first, first.isASCII, first.isLetter else { return false }
      return text.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || "+-.".contains($0)) }
    }
  }
}

extension UInt8 {
  fileprivate var isHexDigit: Bool {
    (0x30...0x39).contains(self) || (0x41...0x46).contains(self) || (0x61...0x66).contains(self)
  }
}
