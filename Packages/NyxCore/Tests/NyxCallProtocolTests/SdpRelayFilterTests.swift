import Testing

@testable import NyxCallProtocol

struct SdpRelayFilterTests {
  private static let sdp = [
    "v=0",
    "a=ice-ufrag:Xy7q",
    "a=candidate:1 1 udp 2122260223 192.168.1.5 50000 typ host generation 0",
    "a=candidate:2 1 udp 1686052607 203.0.113.9 50001 typ srflx raddr 192.168.1.5 rport 50000",
    "a=candidate:3 1 udp 41885439 104.30.1.1 61234 typ relay raddr 203.0.113.9 rport 50001 generation 0",
    "a=end-of-candidates",
    "",
  ].joined(separator: "\r\n")

  @Test("only relay candidates stay and their related address is blanked")
  func filtersAndBlanks() {
    let result = SdpRelayFilter.filter(Self.sdp)
    #expect(result.removedCandidates == 2)
    #expect(result.relayCandidates == 1)
    #expect(!result.sdp.contains("typ host"))
    #expect(!result.sdp.contains("typ srflx"))
    #expect(result.sdp.contains("typ relay raddr 0.0.0.0 rport 0 generation 0\r\n"))
    #expect(!result.sdp.contains("203.0.113.9"))
    #expect(result.sdp.contains("a=ice-ufrag:Xy7q\r\n"))
    #expect(result.sdp.hasSuffix("a=end-of-candidates\r\n"))
  }

  @Test("an sdp without candidates is unchanged")
  func untouched() {
    let sdp = "v=0\r\na=ice-ufrag:abc\r\n"
    #expect(SdpRelayFilter.filter(sdp).sdp == sdp)
  }

  @Test("a trickled candidate is kept only when it is a relay candidate")
  func trickled() {
    let relay =
      "candidate:1 1 udp 41885439 104.30.1.1 61234 typ relay raddr 203.0.113.9 rport 50001 generation 0 ufrag Xy7q"
    #expect(
      SdpRelayFilter.relayCandidate(relay)
        == "candidate:1 1 udp 41885439 104.30.1.1 61234 typ relay raddr 0.0.0.0 rport 0 generation 0 ufrag Xy7q"
    )
    #expect(
      SdpRelayFilter.relayCandidate("candidate:2 1 udp 1 1.1.1.1 1 typ host generation 0") == nil)
  }

  @Test("the address, the type and the ufrag of a candidate read")
  func reads() {
    let line = "candidate:1 1 udp 41885439 104.30.1.1 61234 typ relay generation 0 ufrag Xy7q"
    #expect(SdpRelayFilter.address(of: line) == "104.30.1.1:61234")
    #expect(SdpRelayFilter.candidateType(of: line) == "relay")
    #expect(SdpRelayFilter.ufrag(of: line) == "Xy7q")
    #expect(SdpRelayFilter.iceUfrag(of: Self.sdp) == "Xy7q")
  }
}
