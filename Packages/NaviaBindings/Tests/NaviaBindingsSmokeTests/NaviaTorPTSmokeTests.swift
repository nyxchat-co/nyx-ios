import CryptoKit
import Foundation
import NaviaPT
@preconcurrency import NaviaTor
import Testing

/// navia-tor's dynamic framework and go-pt's static one, linked into a Swift 6 module the way the
/// module that starts Tor will link them: a call through each library crosses the FFI, and the
/// UniFFI contract check of the first NaviaTor call fails the test when the bindings and the
/// framework come from different builds.
struct NaviaTorPTSmokeTests {
  /// "nyx-pow-1" || nonce || did || n as 8 little-endian bytes, as rust-tor/README.md writes it.
  private static func powDigest(nonce: Data, did: String, n: UInt64) -> SHA256.Digest {
    var preimage = Data("nyx-pow-1".utf8)
    preimage.append(nonce)
    preimage.append(Data(did.utf8))
    withUnsafeBytes(of: n.littleEndian) { preimage.append(contentsOf: $0) }
    return SHA256.hash(data: preimage)
  }

  /// The leading zero bits of `digest`, counted from the high bit of the first byte.
  private static func leadingZeroBits(of digest: SHA256.Digest) -> Int {
    var count = 0
    for byte in digest {
      if byte == 0 {
        count += 8
        continue
      }
      return count + byte.leadingZeroBitCount
    }
    return count
  }

  @Test("the proof of work solved through navia_torFFI is the smallest counter of its challenge")
  func powSolveAndVerify() async throws {
    let nonce = Data((0..<16).map { UInt8($0) })
    let did = "did:peer:2.smoke"
    let bits: UInt32 = 8
    let n = try await powSolve(nonce: nonce, did: did, bits: bits, cancel: PowCancel())

    #expect(try powVerify(nonce: nonce, did: did, bits: bits, n: n))
    #expect(Self.leadingZeroBits(of: Self.powDigest(nonce: nonce, did: did, n: n)) >= Int(bits))
    // The smallest counter: no lower one has the leading zero bits.
    for lower in 0..<n {
      #expect(
        Self.leadingZeroBits(of: Self.powDigest(nonce: nonce, did: did, n: lower)) < Int(bits))
    }
  }

  @Test("a nonce of another length comes back as TorError.InvalidPowArgument")
  func powVerifyRefusesAShortNonce() {
    do {
      _ = try powVerify(nonce: Data(count: 15), did: "did:peer:2.smoke", bits: 8, n: 0)
      Issue.record("powVerify accepted a 15-byte nonce")
    } catch TorError.InvalidPowArgument {
    } catch {
      Issue.record("powVerify threw \(error), expected TorError.InvalidPowArgument")
    }
  }

  @Test("the built-in Snowflake bridge lines come through navia_torFFI")
  func builtinBridgeLines() {
    let lines = builtinSnowflakeBridgeLines()
    #expect(!lines.isEmpty)
    #expect(lines.allSatisfy { $0.hasPrefix("Bridge snowflake ") })
  }

  @Test("no go-pt transport runs before it is started")
  func transportsAreStopped() {
    NaviaptStopAll()
    for transport in [NaviaptTransportSnowflake, NaviaptTransportWebtunnel] {
      #expect(NaviaptState(transport) == NaviaptStateStopped)
      #expect(NaviaptPort(transport) == 0)
    }
  }
}
