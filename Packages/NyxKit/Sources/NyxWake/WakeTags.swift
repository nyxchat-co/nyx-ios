import CryptoKit
import Foundation
import NyxFoundation

/// The tags a mailbox's wake key gives (`docs/protocols/mailboxes.md`, "The wake log"):
/// `HMAC-SHA256(key, "nyx-wake-tag/1" || u32be(day) || u8(n))[0..8]`, with `day` the unix day and
/// `n` in `0..<48`. A tag is read as a big-endian `UInt64`, so a log of thousands of entries is
/// matched with a hash lookup. Platform crypto only: no Navia, so a closed app computes them with no
/// key open. The same vectors as nyx-android's `WakeTags`.
public enum WakeTags {
  public static let keyBytes = 32

  private static let label = Data("nyx-wake-tag/1".utf8)
  private static let padLabel = Data("nyx-wake-pad/1".utf8)
  private static let slotLabel = Data("nyx-wake-slot/1".utf8)
  static let slotIdBytes = 8

  /// The tag of `key` (32 bytes) for `day` and `n`.
  public static func tag(key: Data, day: UInt32, n: Int) -> UInt64 {
    precondition(key.count == keyBytes, "The wake key is not 32 bytes")
    precondition(
      (0..<AppConstants.Mailbox.tagsPerDay).contains(n), "The tag number is out of range")
    return tag(of: SymmetricKey(data: key), day: day, n: n)
  }

  /// All the tags of `key` for `day`.
  public static func tags(of key: Data, day: UInt32) -> [UInt64] {
    precondition(key.count == keyBytes, "The wake key is not 32 bytes")
    let symmetric = SymmetricKey(data: key)
    return (0..<AppConstants.Mailbox.tagsPerDay).map { tag(of: symmetric, day: day, n: $0) }
  }

  /// The tags of `key` for `day` as `tagsPerDay × tagBytes` big-endian bytes.
  public static func dayBytes(of key: Data, day: UInt32) -> Data {
    var out = Data(capacity: AppConstants.Mailbox.tagsPerDay * AppConstants.Mailbox.tagBytes)
    for tag in tags(of: key, day: day) {
      withUnsafeBytes(of: tag.bigEndian) { out.append(contentsOf: $0) }
    }
    return out
  }

  /// The id of the slot of `key`: the first 8 bytes of `HMAC-SHA256(key, "nyx-wake-slot/1")`,
  /// unpadded base64url.
  public static func slotId(of key: Data) -> String {
    precondition(key.count == keyBytes, "The wake key is not 32 bytes")
    let mac = HMAC<SHA256>.authenticationCode(for: slotLabel, using: SymmetricKey(data: key))
    return Base64Url.encode(Data(mac.prefix(slotIdBytes)))
  }

  /// The wake key of the `index`th padding slot: `HMAC-SHA256(seed, "nyx-wake-pad/1" || u32be(index))`.
  /// A padding slot then has an id and tags of the same shape as a real one, and the same ones at
  /// every rebuild.
  public static func padKey(seed: Data, index: Int) -> Data {
    precondition(seed.count == keyBytes, "The padding seed is not 32 bytes")
    var message = padLabel
    withUnsafeBytes(of: UInt32(index).bigEndian) { message.append(contentsOf: $0) }
    return Data(HMAC<SHA256>.authenticationCode(for: message, using: SymmetricKey(data: seed)))
  }

  private static func tag(of key: SymmetricKey, day: UInt32, n: Int) -> UInt64 {
    var message = label
    withUnsafeBytes(of: day.bigEndian) { message.append(contentsOf: $0) }
    message.append(UInt8(n))
    let mac = HMAC<SHA256>.authenticationCode(for: message, using: key)
    return mac.prefix(AppConstants.Mailbox.tagBytes).reduce(0) { $0 << 8 | UInt64($1) }
  }
}
