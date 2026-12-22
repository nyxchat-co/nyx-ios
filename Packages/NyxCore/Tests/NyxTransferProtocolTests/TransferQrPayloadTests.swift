import Foundation
import NyxFoundation
import Testing

@testable import NyxTransferProtocol

/// The port of nyx-android's `TransferQrPayloadTest`, and the parser against the verdicts
/// nyx-android's own `TransferQrPayload.parse` gave for the inputs of the fixture.
struct TransferQrPayloadTests {
  private let now: Int64 = 1_000_000

  private func endpoint(_ ip: String, port: UInt16 = 40_000) -> TransferEndpoint {
    guard let address = IPv4Address(ip) else { preconditionFailure("not an address: \(ip)") }
    return TransferEndpoint(address: address, port: port)
  }

  private func payload(
    addrs: [TransferEndpoint]? = nil, exp: Int64? = nil
  ) -> TransferQrPayload {
    TransferQrPayload(
      addrs: addrs ?? [endpoint("192.168.1.20")], pk: [UInt8](repeating: 1, count: 32),
      sid: [UInt8](repeating: 2, count: 16),
      psk: SecretBytes(copying: [UInt8](repeating: 3, count: 16)), expMillis: exp ?? now + 120_000)
  }

  private func raw(_ json: String) -> String { Base64Url.encode(Array(json.utf8)) }

  private let pk = Base64Url.encode([UInt8](repeating: 0, count: 32))
  private let sid = Base64Url.encode([UInt8](repeating: 0, count: 16))

  private func json(
    addrs: String = "\"10.0.0.2:5000\"", exp: Int64? = nil, extra: String = "", pk: String? = nil,
    v: Int = 1
  ) -> String {
    "{\"v\":\(v),\"addrs\":[\(addrs)],\"pk\":\"\(pk ?? self.pk)\",\"sid\":\"\(sid)\","
      + "\"psk\":\"\(sid)\",\"exp\":\(exp ?? now + 1000)\(extra)}"
  }

  private func parse(_ qr: String, at time: Int64? = nil) -> TransferQrPayload? {
    TransferQrPayload.parse(qr, nowMillis: time ?? now, policy: .privateLan)
  }

  @Test("should round trip")
  func roundTrips() throws {
    let original = payload(addrs: [
      endpoint("192.168.1.20", port: 1234), endpoint("10.1.2.3", port: 55),
    ])
    let parsed = try #require(parse(original.encode()))
    #expect(parsed.addrs == original.addrs)
    #expect(parsed.pk == original.pk)
    #expect(parsed.sid == original.sid)
    #expect(parsed.psk.array == original.psk.array)
    #expect(parsed.expMillis == original.expMillis)
  }

  @Test("should refuse an expired code")
  func refusesExpired() {
    let code = payload(exp: now + 120_000).encode()
    #expect(parse(code, at: now + 120_000 + TransferQrPayload.skewMillis) == nil)
    #expect(parse(code, at: now + 120_000 + TransferQrPayload.skewMillis - 1) != nil)
  }

  @Test("should tolerate clock skew both ways")
  func toleratesClockSkewBothWays() {
    let code = payload(exp: now + 120_000).encode()
    // the new phone's clock 5 minutes ahead: the code looks expired but is within the skew
    #expect(parse(code, at: now + 300_000) != nil)
    // the new phone's clock 5 minutes behind: the code looks long-lived but is within the skew
    #expect(parse(code, at: now - 300_000) != nil)
  }

  @Test("should refuse an expiry far in the future")
  func refusesAnExpiryFarInTheFuture() {
    #expect(parse(payload(exp: now + 3_600_000).encode()) == nil)
    let limit = TransferQrPayload.maxLifetimeMillis + TransferQrPayload.skewMillis
    #expect(parse(payload(exp: now + limit + 1).encode()) == nil)
  }

  @Test("should refuse public and loopback addresses")
  func refusesPublicAndLoopbackAddresses() {
    let addresses = [
      "8.8.8.8", "127.0.0.1", "172.32.0.1", "172.15.0.1", "100.64.0.1", "0.0.0.0",
      "255.255.255.255", "169.253.1.1", "224.0.0.1",
    ]
    for ip in addresses {
      #expect(parse(payload(addrs: [endpoint(ip)]).encode()) == nil, "\(ip)")
    }
  }

  @Test("should refuse the whole payload for one bad address")
  func oneBadAddressRefusesTheWholePayload() {
    #expect(parse(payload(addrs: [endpoint("192.168.1.2"), endpoint("8.8.8.8")]).encode()) == nil)
  }

  @Test("should accept every private and link-local range")
  func acceptsEveryPrivateAndLinkLocalRange() {
    let ranges = [
      "10.0.0.1", "10.255.255.254", "172.16.0.1", "172.31.255.1", "192.168.0.1", "169.254.7.7",
      "172.20.10.1",
    ]
    for ip in ranges {
      #expect(AddressPolicy.privateLan.allows(endpoint(ip).address), "\(ip)")
    }
    #expect(!AddressPolicy.privateLan.allows(endpoint("127.0.0.1").address))
  }

  @Test("should refuse more than eight addresses and none")
  func refusesMoreThanEightAddressesAndNone() {
    let nine = (1...9).map { endpoint("192.168.1.\($0)") }
    #expect(parse(payload(addrs: nine).encode()) == nil)
    let eight = (1...8).map { endpoint("192.168.1.\($0)") }
    #expect(parse(payload(addrs: eight).encode()) != nil)
    #expect(parse(raw(json(addrs: ""))) == nil)
  }

  @Test("should refuse oversized and malformed input")
  func refusesOversizedAndMalformedInput() {
    #expect(parse(String(repeating: "A", count: 5000)) == nil)
    #expect(parse("") == nil)
    #expect(parse("%%%not base64%%%") == nil)
    #expect(parse(raw("[]")) == nil)
    #expect(parse(raw(json() + " trailing")) == nil)
    // a good payload parses, so the refusals above are about their content
    #expect(parse(raw(json())) != nil)
  }

  @Test("should refuse wrong field sizes, version and unknown fields")
  func refusesWrongFieldSizesVersionAndUnknownFields() {
    let longPk = Base64Url.encode([UInt8](repeating: 0, count: 33))
    #expect(parse(raw(json(pk: longPk))) == nil)
    #expect(parse(raw(json(v: 2))) == nil)
    #expect(parse(raw(json(extra: ",\"x\":1"))) == nil)
    let long = "\"10.0.0.2:5000\",\"" + String(repeating: "9", count: 300) + "\""
    #expect(parse(raw(json(addrs: long))) == nil)
  }

  @Test("should refuse malformed addresses")
  func refusesMalformedAddresses() {
    let addresses = [
      "10.0.0.2", "10.0.0.2:0", "10.0.0.2:65536", "10.0.0.2:-1", "10.0.0.256:5", "010.0.0.2:5",
      "10.0.0:5", "localhost:5", "[::1]:5", "10.0.0.2:5:6", "10.0.0.2: 5",
    ]
    for address in addresses {
      #expect(parse(raw(json(addrs: "\"\(address)\""))) == nil, "\(address)")
    }
  }

  @Test("should say nothing of its content in its description")
  func toStringHidesEverything() {
    let text = String(describing: payload())
    #expect(!text.contains("192.168"))
    #expect(!text.contains("AQEB"))
    #expect(text == "TransferQrPayload")
  }

  // MARK: - Beyond nyx-android's tests

  @Test("should zero the secret on wipe")
  func wipeZeroesThePsk() {
    let code = payload()
    code.wipe()
    #expect(code.psk.array == [UInt8](repeating: 0, count: 16))
  }

  @Test("should take a clock at the edges of a Long the way the JVM does")
  func clockArithmeticWraps() throws {
    // The fixture's cases run the edges against Android's own arithmetic; this one only has to
    // finish without a trap on the wrapped sums.
    let code = payload(exp: now + 120_000).encode()
    _ = parse(code, at: .min)
    _ = parse(code, at: .max)
    #expect(parse(code, at: now) != nil)
  }

  // MARK: - Against nyx-android's own output

  @Test("should write the QR text nyx-android's encode wrote")
  func encodeAgreesWithAndroid() throws {
    let cases = try TransferFixture.load().qrEncode
    #expect(cases.count >= 15)
    for expected in cases {
      let addrs = expected.addrs.map { text -> TransferEndpoint in
        let halves = text.split(separator: ":")
        return TransferEndpoint(address: IPv4Address(halves[0])!, port: UInt16(halves[1])!)
      }
      let code = TransferQrPayload(
        addrs: addrs, pk: Hex.bytes(expected.pk), sid: Hex.bytes(expected.sid),
        psk: SecretBytes(copying: Hex.bytes(expected.psk)), expMillis: expected.exp)
      #expect(Array(code.encode().utf8) == Array(expected.text.utf8), "\(expected.name)")
    }
  }

  @Test("should give every verdict nyx-android's parse gave")
  func parseAgreesWithAndroid() throws {
    let cases = try TransferFixture.load().qrParse
    #expect(cases.count > 1000)
    var accepted = 0
    for expected in cases {
      let policy: AddressPolicy =
        expected.policy == "loopback"
        ? AddressPolicy { $0.isLoopback || AddressPolicy.privateLan.allows($0) } : .privateLan
      let parsed = TransferQrPayload.parse(expected.text, nowMillis: expected.now, policy: policy)
      guard let want = expected.expected else {
        #expect(parsed == nil, "\(expected.name) was taken, Android refused it")
        continue
      }
      accepted += 1
      guard let parsed else {
        Issue.record("\(expected.name) was refused, Android took it")
        continue
      }
      #expect(parsed.addrs.map(\.text) == want.addrs, "\(expected.name)")
      #expect(Hex.text(parsed.pk) == want.pk, "\(expected.name)")
      #expect(Hex.text(parsed.sid) == want.sid, "\(expected.name)")
      #expect(Hex.text(parsed.psk.array) == want.psk, "\(expected.name)")
      #expect(parsed.expMillis == want.exp, "\(expected.name)")
    }
    #expect(accepted > 100)
  }

  @Test("should declare the limits nyx-android's code declares")
  func constantsAgreeWithAndroid() throws {
    let constants = try TransferFixture.load().constants
    #expect(TransferQrPayload.version == constants.version)
    #expect(TransferQrPayload.maxAddrs == constants.maxAddrs)
    #expect(TransferQrPayload.ttlMillis == constants.ttlMillis)
    #expect(TransferQrPayload.maxLifetimeMillis == constants.maxLifetimeMillis)
    #expect(TransferQrPayload.skewMillis == constants.skewMillis)
    #expect(TransferQrPayload.maxQrChars == constants.maxQrChars)
    #expect(TransferFraming.maxHandshakeFrame == constants.maxHandshakeFrame)
    #expect(PairingCrypto.keySize == constants.keySize)
  }
}
