import Foundation
import NyxProtocol

/// The code a device that wants to join an account shows (navia's `docs/protocol.md`, 7.6, "Link
/// code"): its link DID, a nonce, the privacy level it runs at, its platform and the short bundle
/// a session to the link DID starts from. The ML-KEM key is parked with the mediator under `did`.
/// Its description names nothing.
public struct LinkCode: Sendable, Equatable, CustomStringConvertible, CustomDebugStringConvertible {
  public let did: String
  public let nonce: String
  public let level: PrivacyLevel
  public let platform: String
  public let keys: InviteKeys

  public init(did: String, nonce: String, level: PrivacyLevel, platform: String, keys: InviteKeys) {
    self.did = did
    self.nonce = nonce
    self.level = level
    self.platform = platform
    self.keys = keys
  }

  public var description: String { "LinkCode([REDACTED])" }

  public var debugDescription: String { description }
}

/// Writes and reads the link code. Only the Linked devices screen reads one: every other scanner
/// sends a code for which `isLink` is true away.
public enum LinkCodec {
  public static let kind = "link"

  private static let version: Int64 = 1
  private static let nonceChars = 32
  private static let maxDid = 2048
  private static let maxPlatform = 16
  private static let maxCode = 4096

  /// How long a code is valid after the device made it, 10 minutes.
  public static let validity: Duration = .seconds(600)

  /// When the code on show is made anew, so the picture the other device scans is never one that
  /// has lapsed.
  public static let renew: Duration = validity - .seconds(60)

  /// How long the main device waits for the new device's `link-accept` after it sent `link`.
  public static let acceptTimeout: Duration = .seconds(120)

  /// How long the snapshot may go without an item leaving the main device's queue before the link
  /// fails.
  public static let snapshotStall: Duration = .seconds(90)

  /// How long the main device waits, once the snapshot is out, for the new device to report its
  /// first DID: the new device may take a download stall, a whole import and a mint before it
  /// does, so the main device never undoes a link the other still carries on.
  public static let readyTimeout: Duration = joinStall + joinImport + .seconds(120)

  /// How long the new device waits for the next step of the snapshot (the pair, then each chunk)
  /// before its join fails.
  public static let joinStall: Duration = .seconds(180)

  /// How long the new device, the account filed, tries to have its first DID on the lists of the
  /// main device before its join fails.
  public static let joinConfirm: Duration = .seconds(900)

  /// How long a device that gives up a join it had filed tries to tell the main device, before it
  /// erases itself.
  public static let leftNotice: Duration = .seconds(600)

  /// How long the new device may take to file the snapshot it received.
  public static let joinImport: Duration = .seconds(300)

  public static func encode(_ code: LinkCode) -> String {
    var json = JSONObject()
    json.put("v", version)
    json.put("kind", kind)
    json.put("did", code.did)
    json.put("nonce", code.nonce)
    json.put("level", code.level.backupName)
    json.put("platform", code.platform)
    json.put("rk", code.keys.encoded())
    return json.serialized() ?? ""
  }

  /// Whether `text` is JSON that calls itself a link code, however well formed: what every other
  /// scanner refuses.
  public static func isLink(_ text: String) -> Bool {
    guard text.utf8.count <= maxCode, let json = try? JSONObject(parsing: text) else {
      return false
    }
    return json.optString("kind") == kind
  }

  /// The code `text` holds, or nil for anything that is not exactly one.
  public static func parse(_ text: String) -> LinkCode? {
    guard text.utf8.count <= maxCode, let value = try? JSONValue.parseStrict(text),
      case .object(let json) = value, case .integer(version)? = json.opt("v"),
      json.optString("kind") == kind,
      let did = json.optNonEmptyString("did"), did.hasPrefix("did:"), did.utf8.count <= maxDid,
      !did.contains("#"), let nonce = json.optNonEmptyString("nonce"), isNonce(nonce),
      let level = PrivacyLevel(backupName: json.optString("level")),
      let platform = json.optNonEmptyString("platform"), isPlatform(platform),
      let keys = InviteKeys.decode(json.optJSONObject("rk"))
    else { return nil }
    return LinkCode(did: did, nonce: nonce, level: level, platform: platform, keys: keys)
  }

  private static func isNonce(_ text: String) -> Bool {
    text.utf8.count == nonceChars
      && text.utf8.allSatisfy { (0x30...0x39).contains($0) || (0x61...0x66).contains($0) }
  }

  private static func isPlatform(_ text: String) -> Bool {
    (1...maxPlatform).contains(text.utf8.count)
      && text.utf8.allSatisfy {
        (0x30...0x39).contains($0) || (0x61...0x7A).contains($0) || $0 == UInt8(ascii: "-")
      }
  }
}
