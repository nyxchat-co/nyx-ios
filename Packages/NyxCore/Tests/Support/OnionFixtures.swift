import NyxOnion

/// Valid version 3 onion addresses, made from fixed keys with the checksum the Tor specification
/// gives: nyx-android's `OnionFixtures`, byte for byte. Shared by the tests of NyxCore and NyxKit.
public enum OnionFixtures {
  public static let live = "fc5cbqcbiwv3tdg4gt57zrsagc776cg4xsrfsprjg4lbhmouniuc6iid.onion"
  public static let spare = "udqdm3b4sz3rjn272qojdnnzvoi7qhmucpa3drjzmncxfas26x5efuid.onion"
  public static let third = "enbfu2zj4s25sj7posflvikbemyhnxvlujgvtds2nnvupbwqebeewgqd.onion"

  /// A webtunnel bridge line that passes `TorBridgeSetting.Webtunnel.parse`, on a documentation
  /// address.
  public static let webtunnelLine =
    "Bridge webtunnel 192.0.2.5:443 1111111111111111111111111111111111111111 "
    + "url=https://example.invalid/path ver=0.0.3"

  /// `live` then `spare`, as a build that carries both.
  public static let hosts: OnionHosts = {
    guard let hosts = try? OnionHosts.parse("\(live),\(spare)") else {
      preconditionFailure("the fixture addresses must parse")
    }
    return hosts
  }()
}
