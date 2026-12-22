import NyxFoundation

/// The recognition tags of a code's owner: one tag for each kept chat of the owner, mixed with
/// random ones up to exactly `count`, so the set tells neither how many contacts the owner has nor
/// whether it has any. A tag is `ContactFingerprint.knownTag`; only the other end of the chat the
/// tag was made for can tell it from a random one. nyx-android's `KnownTags`.
///
/// The description names the type only: the tags are what the owner's chats look like.
public struct KnownTags: Sendable, Hashable, CustomStringConvertible {
  /// The tags of a set, always.
  public static let count = 512

  /// The bytes of a set: `count` tags of `ContactFingerprint.tagBytes` bytes, one after the other.
  public static let byteCount = count * ContactFingerprint.tagBytes

  private let tags: Set<[UInt8]>

  /// The set `bytes` holds, or nil when it is not exactly `byteCount` bytes.
  public init?(bytes: [UInt8]) {
    guard bytes.count == Self.byteCount else { return nil }
    let size = ContactFingerprint.tagBytes
    tags = Set(stride(from: 0, to: bytes.count, by: size).map { Array(bytes[$0..<$0 + size]) })
  }

  /// The bytes of a set made of `realTags`, the most relevant first: the first `count` of them
  /// shuffled in with random tags, so a real tag's position says nothing.
  public static func build(_ realTags: [[UInt8]]) -> [UInt8] {
    let kept = Array(realTags.prefix(count))
    let padding = (kept.count..<count).map { _ in
      (0..<ContactFingerprint.tagBytes).map { _ in UInt8.random(in: .min ... .max) }
    }
    return (kept + padding).shuffled().flatMap { $0 }
  }

  /// Whether `tag` is one of them, compared by bytes.
  public func contains(_ tag: [UInt8]) -> Bool {
    tags.contains(tag)
  }

  public var description: String { "KnownTags" }
}

/// The members the invite handshake carries for contact verification (`docs/protocols/whistles.md`,
/// "Messages, receipts and the ratchet", "Contact verification"): `shown`, `pair` and, for a word
/// code, `known` on the INVITE-ACCEPT. The members are read leniently: one that cannot be read is
/// absent, and the handshake goes on as it does without it. nyx-android's
/// `InviteVerificationCodec`.
public enum InviteVerificationBody {
  public static let fieldKnown = "known"
  public static let fieldShown = "shown"
  public static let fieldPair = "pair"

  /// Whether an INVITE-ACCEPT `body` says `"shown": true`: only the boolean true counts.
  public static func parseShown(_ body: JSONValue?) -> Bool {
    if case .bool(true)? = body?.objectValue?.opt(fieldShown) { return true }
    return false
  }

  /// The pair secret an INVITE-ACCEPT `body` carries: canonical unpadded base64url of exactly
  /// `ContactFingerprint.pairSecretBytes` bytes, else nil.
  public static func parsePair(_ body: JSONValue?) -> [UInt8]? {
    guard let text = body?.objectValue?.opt(fieldPair)?.stringValue,
      let pair = Base64Url.decode(text, length: ContactFingerprint.pairSecretBytes)
    else { return nil }
    return Array(pair)
  }

  /// The recognition tags an INVITE-ACCEPT `body` carries: canonical unpadded base64url of exactly
  /// `KnownTags.byteCount` bytes, else nil.
  public static func parseKnown(_ body: JSONValue?) -> KnownTags? {
    guard let text = body?.objectValue?.opt(fieldKnown)?.stringValue,
      let bytes = Base64Url.decode(text, length: KnownTags.byteCount)
    else { return nil }
    return KnownTags(bytes: Array(bytes))
  }
}
