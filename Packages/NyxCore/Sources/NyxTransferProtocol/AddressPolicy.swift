/// A literal IPv4 address: what a transfer listens on or dials, never a host name that DNS would
/// resolve. The port of `java.net.Inet4Address` as the transfer uses it.
public struct IPv4Address: Sendable, Hashable, CustomStringConvertible {
  /// The four octets, most significant first.
  public let octets: [UInt8]

  /// The address `a.b.c.d`.
  public init(_ a: UInt8, _ b: UInt8, _ c: UInt8, _ d: UInt8) {
    octets = [a, b, c, d]
  }

  /// The address of four octets.
  ///
  /// - Precondition: `octets` has four elements.
  public init(octets: [UInt8]) {
    precondition(octets.count == 4, "an IPv4 address has four octets")
    self.octets = octets
  }

  /// The address of `text`, four decimal octets of one to three ASCII digits, without a leading
  /// zero and at most 255, or nil for any other text. nyx-android's QR parser reads an address
  /// the same way.
  public init?(_ text: some StringProtocol) {
    // Split on the UTF-8 bytes: a Character can join a dot to a combining mark that follows it.
    let parts = text.utf8.split(separator: UInt8(ascii: "."), omittingEmptySubsequences: false)
    guard parts.count == 4 else { return nil }
    var octets: [UInt8] = []
    for part in parts {
      let digits = Array(part)
      guard (1...3).contains(digits.count), digits.allSatisfy({ (0x30...0x39).contains($0) }),
        digits.count == 1 || digits[0] != 0x30,
        let octet = UInt8(String(decoding: digits, as: UTF8.self))
      else { return nil }
      octets.append(octet)
    }
    self.octets = octets
  }

  /// 127.0.0.0/8, which `Inet4Address.isLoopbackAddress` tests the same way.
  public var isLoopback: Bool { octets[0] == 127 }

  /// 0.0.0.0, `Inet4Address.isAnyLocalAddress`.
  public var isAnyLocal: Bool { octets.allSatisfy { $0 == 0 } }

  /// The dotted decimal text.
  public var description: String {
    octets.map { String($0) }.joined(separator: ".")
  }
}

/// Which addresses a transfer may listen on or dial. The default, `privateLan`, is what keeps a QR
/// code from making the new phone connect to an internet host: private IPv4 only. Tests inject a
/// policy that also lets loopback through.
public struct AddressPolicy: Sendable {
  private let rule: @Sendable (IPv4Address) -> Bool

  /// A policy that allows what `rule` allows.
  public init(_ rule: @escaping @Sendable (IPv4Address) -> Bool) {
    self.rule = rule
  }

  /// Whether `address` may be listened on or dialled.
  public func allows(_ address: IPv4Address) -> Bool { rule(address) }

  /// 10/8, 172.16/12, 192.168/16 and link-local 169.254/16. Nothing else, loopback included.
  public static let privateLan = AddressPolicy { address in
    let first = address.octets[0]
    let second = address.octets[1]
    return first == 10 || (first == 172 && (16...31).contains(second))
      || (first == 192 && second == 168) || (first == 169 && second == 254)
  }
}
