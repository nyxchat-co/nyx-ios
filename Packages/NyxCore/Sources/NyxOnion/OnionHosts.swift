import NyxProtocol

/// The onion addresses of the mediator that this build carries (`MEDIATOR_ONION_HOSTS`,
/// the live address first, then the cold spare), as one validated
/// list.
///
/// Each entry is a version 3 address as navia-tor checks it at `start`: 56 lowercase base32
/// characters and `.onion`, which decode to a public key, a two-byte checksum and the version byte
/// 3. A name with a scheme, a port, a path, a subdomain, a capital or a trailing dot is not an
/// address here: the dial policy lowercases the host of every URL, so the list is matched exactly
/// and a capital would never match. One to `maxHosts` entries (navia-tor's limit), no repeats.
///
/// `scripts/tor/onion_hosts.py` applies the same rules to the build setting before it is baked
/// into `Info.plist` and into the ATS exceptions, so a build whose list does not pass here is never
/// made.
///
/// A host is the one thing a whistle source must keep from the mediator's operator, so
/// `description` and the reflection name a count only.
public struct OnionHosts: Sendable, Equatable, CustomStringConvertible, CustomReflectable {
  /// navia-tor's limit of onion hosts.
  public static let maxHosts = 8

  /// No address: the build carries none, and no whistle path can start Tor.
  public static let none = OnionHosts(hosts: [])

  /// The `Info.plist` key of the list, written as `$(MEDIATOR_ONION_HOSTS)` and filled in by the
  /// build from the setting of the same name, as nyx-android bakes `BuildConfig.MEDIATOR_ONION_HOSTS`.
  public static let infoKey = "NyxMediatorOnionHosts"

  /// The addresses, in the order the build listed them.
  public let hosts: [String]

  private init(hosts: [String]) {
    self.hosts = hosts
  }

  /// Whether no address is baked in.
  public var isEmpty: Bool { hosts.isEmpty }

  /// Whether `host` is one of the baked addresses: exact, as the dial policy spells a host
  /// (lowercase).
  public func contains(_ host: String) -> Bool {
    hosts.contains { $0.utf8.elementsEqual(host.utf8) }
  }

  public var description: String { "OnionHosts(count=\(hosts.count))" }

  public var customMirror: Mirror { Mirror(self, children: ["count": hosts.count]) }

  /// The list in `raw`: comma separated, blanks around an entry ignored, and an empty `raw` is the
  /// empty list.
  ///
  /// - Throws: `InvalidOnionHostsError` when an entry is not a version 3 address, an entry is
  ///   empty (a doubled or trailing comma), one repeats, or there are more than `maxHosts`.
  public static func parse(_ raw: String) throws -> OnionHosts {
    if AndroidText.isBlank(raw) { return .none }
    let entries = raw.utf8.split(separator: UInt8(ascii: ","), omittingEmptySubsequences: false)
      .map { AndroidText.trim(String(decoding: $0, as: UTF8.self)) }
    if entries.count > maxHosts { throw InvalidOnionHostsError(reason: .tooMany) }
    for entry in entries {
      if entry.isEmpty { throw InvalidOnionHostsError(reason: .emptyEntry) }
      if !isV3Address(entry) { throw InvalidOnionHostsError(reason: .notAV3Address) }
    }
    var seen = Set<[UInt8]>()
    for entry in entries where !seen.insert(Array(entry.utf8)).inserted {
      throw InvalidOnionHostsError(reason: .duplicate)
    }
    return OnionHosts(hosts: entries)
  }

  /// The list a build's `Info.plist` carries, or no address when the key is missing, unexpanded
  /// or holds a list that does not parse: a bad value is only a build made some other way
  /// (`scripts/tor/onion_hosts.py` refuses to build it), and it degrades to no address, so Tor
  /// reports `no_onion_hosts` and no whistle path starts it, rather than failing the app's start.
  public static func from(info: [String: Any]?) -> OnionHosts {
    guard let raw = info?[infoKey] as? String, !raw.contains("$(") else { return .none }
    return (try? parse(raw)) ?? .none
  }

  /// Whether `name` is a `.onion` name of any kind, which only Tor may resolve: `onion` itself or
  /// anything under it, in any case, with or without trailing dots.
  public static func isOnionName(_ name: String) -> Bool {
    var bare = Array(AndroidText.lowercase(name).utf8)
    while bare.last == UInt8(ascii: ".") { bare.removeLast() }
    return bare.elementsEqual(onionLabel) || bare.reversed().starts(with: onionSuffix.reversed())
  }

  private static let onionLabel = Array("onion".utf8)
  private static let onionSuffix = Array(".onion".utf8)
  private static let base32 = Array("abcdefghijklmnopqrstuvwxyz234567".utf8)
  private static let checksumPrefix = Array(".onion checksum".utf8)
  private static let labelLength = 56
  private static let keyBytes = 32
  private static let checksumBytes = 2
  private static let version: UInt8 = 3

  private static func isV3Address(_ entry: String) -> Bool {
    let bytes = Array(entry.utf8)
    guard bytes.count == labelLength + onionSuffix.count,
      bytes.suffix(onionSuffix.count).elementsEqual(onionSuffix)
    else { return false }
    let label = bytes[..<labelLength]
    guard label.allSatisfy({ base32.contains($0) }) else { return false }
    let decoded = decodeBase32(label)
    guard decoded[keyBytes + checksumBytes] == version else { return false }
    let key = Array(decoded[..<keyBytes])
    let checksum = Array(decoded[keyBytes..<(keyBytes + checksumBytes)])
    let expected = Sha3256.digest(checksumPrefix + key + [version])
    return Array(expected[..<checksumBytes]) == checksum
  }

  /// `label` is lowercase base32 with no padding and a multiple of 8 characters.
  private static func decodeBase32(_ label: ArraySlice<UInt8>) -> [UInt8] {
    var out: [UInt8] = []
    out.reserveCapacity(label.count * 5 / 8)
    var buffer: UInt32 = 0
    var bits = 0
    for char in label {
      buffer = (buffer << 5) | UInt32(base32.firstIndex(of: char) ?? 0)
      bits += 5
      if bits >= 8 {
        bits -= 8
        out.append(UInt8(truncatingIfNeeded: buffer >> UInt32(bits)))
        buffer &= (1 << UInt32(bits)) - 1
      }
    }
    return out
  }
}

/// `OnionHosts.parse` refused a list. `description` holds the reason only, never an entry.
public struct InvalidOnionHostsError: Error, Sendable, Equatable, CustomStringConvertible {
  public enum Reason: String, Sendable, Equatable {
    case emptyEntry
    case notAV3Address
    case duplicate
    case tooMany
  }

  public let reason: Reason

  public var description: String { "The onion host list is not valid: \(reason.rawValue)" }
}
