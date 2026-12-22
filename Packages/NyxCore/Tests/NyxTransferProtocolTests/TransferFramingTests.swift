import Testing

@testable import NyxTransferProtocol

/// The handshake framing and the address policy against what nyx-android's `TransferFraming` and
/// `AddressPolicy.PrivateLan` answered.
struct TransferFramingTests {
  @Test("should write the frames nyx-android wrote")
  func framesAgreeWithAndroid() throws {
    let cases = try TransferFixture.load().frames.write
    #expect(cases.count == 4)
    for expected in cases {
      #expect(Hex.text(TransferFraming.frame(Hex.bytes(expected.payload))) == expected.frame)
    }
  }

  @Test("should read every frame, and refuse every one, as nyx-android's read did")
  func readsAgreeWithAndroid() throws {
    let cases = try TransferFixture.load().frames.read
    #expect(cases.count == 16)
    for expected in cases {
      do {
        let payload = try TransferFraming.read(Hex.bytes(expected.bytes))
        #expect(expected.failure == nil, "\(expected.name) was read, Android refused it")
        #expect(Hex.text(payload) == expected.payload, "\(expected.name)")
      } catch {
        let failure = error == .protocolViolation ? "Protocol" : "PeerClosed"
        #expect(expected.failure == failure, "\(expected.name)")
      }
    }
  }

  @Test("should refuse a length above the cap before it waits for the payload")
  func lengthIsCheckedBeforeThePayload() {
    // Only the header is here; a reader would otherwise report a closed peer.
    #expect(throws: TransferFramingError.protocolViolation) {
      _ = try TransferFraming.read([0x00, 0x00, 0x00, 0x41])
    }
    #expect(throws: TransferFramingError.protocolViolation) {
      _ = try TransferFraming.payloadLength(header: [0xFF, 0xFF, 0xFF, 0xFF], maximum: 64)
    }
    #expect(throws: TransferFramingError.protocolViolation) {
      _ = try TransferFraming.payloadLength(header: [0x80, 0x00, 0x00, 0x00], maximum: 64)
    }
  }

  @Test("should read a payload of the cap and one of none")
  func capAndEmpty() throws {
    #expect(try TransferFraming.payloadLength(header: [0, 0, 0, 64], maximum: 64) == 64)
    #expect(try TransferFraming.payloadLength(header: [0, 0, 0, 0], maximum: 64) == 0)
  }

  @Test("should allow every address range nyx-android's PrivateLan allows, and no other")
  func privateLanAgreesWithAndroid() throws {
    let expected = try TransferFixture.load().privateLan
    let prefixes = Set(expected.allowedPrefixes)
    #expect(prefixes.count == 274)
    for first in 0...255 {
      for second in 0...255 {
        let allowed = prefixes.contains("\(first).\(second)")
        for tail in [(0, 0), (255, 255), (7, 9)] {
          let address = IPv4Address(UInt8(first), UInt8(second), UInt8(tail.0), UInt8(tail.1))
          #expect(AddressPolicy.privateLan.allows(address) == allowed, "\(address)")
        }
      }
    }
    for sample in expected.samples {
      let address = try #require(IPv4Address(sample.address))
      #expect(AddressPolicy.privateLan.allows(address) == sample.allowed, "\(sample.address)")
    }
  }

  @Test("should read a dotted address the way the QR parser does")
  func addressText() {
    #expect(IPv4Address("192.168.1.20")?.octets == [192, 168, 1, 20])
    #expect(IPv4Address("0.0.0.0")?.isAnyLocal == true)
    #expect(IPv4Address("127.9.9.9")?.isLoopback == true)
    #expect(IPv4Address("128.0.0.1")?.isLoopback == false)
    for text in [
      "", "1.2.3", "1.2.3.4.5", "1.2.3.256", "01.2.3.4", "1.2.3.+4", "1.2.3.-4", "1.2.3.", ".1.2.3",
      "1..2.3", "1.2.3.4 ", "a.b.c.d", "1.2.3.١", "1.2.3.4\u{301}",
    ] {
      #expect(IPv4Address(text) == nil, "\(text)")
    }
    #expect("\(IPv4Address(10, 0, 0, 2))" == "10.0.0.2")
  }
}
