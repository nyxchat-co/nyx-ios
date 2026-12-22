import Foundation
import NyxFoundation

/// One `ip:port` of the old phone. The address is a literal IPv4, never resolved through DNS.
public struct TransferEndpoint: Sendable, Hashable {
  public let address: IPv4Address
  public let port: UInt16

  public init(address: IPv4Address, port: UInt16) {
    self.address = address
    self.port = port
  }

  /// The `ip:port` text. Not for logs.
  public var text: String { "\(address):\(port)" }
}

/// The content of the transfer QR code: `{v:1, addrs:[ip:port...], pk, sid, psk, exp}` as JSON, then
/// base64url without padding. `pk` is the old phone's ephemeral X25519 public key (32 bytes), `sid`
/// the session id (16), `psk` the secret the QR proves knowledge of (16), `expMillis` the expiry in
/// unix milliseconds (now + 120 s).
///
/// `parse` is strict: bounded sizes, at most `maxAddrs` addresses, the exact key set, every address
/// a literal IPv4 that the `AddressPolicy` allows. One refused address refuses the whole code. The
/// JSON is read as gson's strict reader reads it (`StrictJSONReader`), and the base64 as the JDK's
/// URL decoder does (`Base64Url.decodeLeniently`), so the two platforms agree on every text.
///
/// Holds a secret: its description says nothing, and `wipe()` zeroes `psk`. Not `Sendable`, as
/// `SecretBytes` is not: one session owns it.
public final class TransferQrPayload: CustomStringConvertible {
  public static let version = 1
  public static let maxAddrs = 8
  public static let ttlMillis: Int64 = 120_000

  /// A code that claims to live longer than this (plus `skewMillis`) is refused.
  public static let maxLifetimeMillis: Int64 = 600_000

  /// Tolerated difference between the two phones' clocks. The old phone enforces the real 120 s
  /// window on its own monotonic clock; the new phone only refuses a code that is plainly stale.
  public static let skewMillis: Int64 = 600_000
  public static let maxQrChars = 1024

  private static let maxJsonBytes = 768
  private static let maxAddrChars = 21
  private static let keys: Set<[UInt16]> = Set(
    ["v", "addrs", "pk", "sid", "psk", "exp"].map { Array($0.utf16) })

  public let addrs: [TransferEndpoint]
  public let pk: [UInt8]
  public let sid: [UInt8]
  public let psk: SecretBytes
  public let expMillis: Int64

  public init(
    addrs: [TransferEndpoint], pk: [UInt8], sid: [UInt8], psk: SecretBytes, expMillis: Int64
  ) {
    self.addrs = addrs
    self.pk = pk
    self.sid = sid
    self.psk = psk
    self.expMillis = expMillis
  }

  /// The QR text. Its UTF-8 bytes are the first part of the pairing transcript.
  public func encode() -> String {
    let addresses = addrs.map { "\"\($0.text)\"" }.joined(separator: ",")
    let pskText = psk.withUnsafeBytes { Base64Url.encode($0) }
    let json =
      "{\"v\":\(Self.version),\"addrs\":[\(addresses)],\"pk\":\"\(Base64Url.encode(pk))\","
      + "\"sid\":\"\(Base64Url.encode(sid))\",\"psk\":\"\(pskText)\",\"exp\":\(expMillis)}"
    return Base64Url.encode(Array(json.utf8))
  }

  /// Zeroes `psk`.
  public func wipe() {
    psk.wipe()
  }

  public var description: String { "TransferQrPayload" }

  /// The payload of `qr`, or nil when it is malformed, expired at `nowMillis`, or names an address
  /// `policy` refuses.
  ///
  /// The clock arithmetic wraps as a `Long`'s does.
  public static func parse(
    _ qr: String, nowMillis: Int64, policy: AddressPolicy
  ) -> TransferQrPayload? {
    guard !qr.isEmpty, qr.utf16.count <= maxQrChars else { return nil }
    guard let raw = Base64Url.decodeLeniently(qr), !raw.isEmpty, raw.count <= maxJsonBytes,
      case .object(let object)? = StrictJSONReader.read(Array(raw)), Set(object.keys) == keys
    else { return nil }
    func member(_ name: String) -> StrictJSONReader.Value? { object[Array(name.utf16)] }
    guard case .number(let version)? = member("v"), version == String(Self.version),
      let exp = integer(member("exp")),
      !(exp <= nowMillis &- skewMillis || exp &- nowMillis > maxLifetimeMillis &+ skewMillis),
      let pk = bytes(member("pk"), size: 32),
      let sid = bytes(member("sid"), size: 16),
      let psk = bytes(member("psk"), size: 16),
      case .array(let elements)? = member("addrs"),
      (1...maxAddrs).contains(elements.count)
    else { return nil }
    var endpoints: [TransferEndpoint] = []
    for element in elements {
      guard case .string(let text) = element, let endpoint = endpoint(text, policy: policy) else {
        return nil
      }
      endpoints.append(endpoint)
    }
    return TransferQrPayload(
      addrs: endpoints, pk: pk, sid: sid, psk: SecretBytes(copying: psk), expMillis: exp)
  }

  /// The digits of a number member: at most 15 of them, no sign, no fraction, no exponent.
  private static func integer(_ value: StrictJSONReader.Value?) -> Int64? {
    guard case .number(let text)? = value, text.utf8.count <= 15,
      text.utf8.allSatisfy({ (0x30...0x39).contains($0) })
    else { return nil }
    return Int64(text)
  }

  /// The `size` bytes of a string member, as the JDK's URL decoder reads it.
  private static func bytes(_ value: StrictJSONReader.Value?, size: Int) -> [UInt8]? {
    guard case .string(let units)? = value, units.count <= 64,
      let decoded = Base64Url.decodeLeniently(String(decoding: units, as: UTF16.self)),
      decoded.count == size
    else { return nil }
    return Array(decoded)
  }

  /// The endpoint of `ip:port`: four plain decimal octets and a port of 1 to 65535, written
  /// without a leading zero, that `policy` allows.
  private static func endpoint(_ units: [UInt16], policy: AddressPolicy) -> TransferEndpoint? {
    // Anything beyond ASCII is neither a digit nor a separator.
    guard units.count <= maxAddrChars, units.allSatisfy({ $0 < 0x80 }) else { return nil }
    let halves = units.split(separator: 0x3A, omittingEmptySubsequences: false)
    guard halves.count == 2,
      let address = IPv4Address(String(decoding: Array(halves[0]), as: UTF16.self))
    else { return nil }
    let port = Array(halves[1])
    guard (1...5).contains(port.count), port.allSatisfy({ (0x30...0x39).contains($0) }),
      port.count == 1 || port[0] != 0x30,
      let number = UInt16(String(decoding: port, as: UTF16.self))
    else { return nil }
    guard number >= 1, policy.allows(address) else { return nil }
    return TransferEndpoint(address: address, port: number)
  }
}
