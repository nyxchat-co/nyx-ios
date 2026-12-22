import Testing

@testable import NyxNetwork

/// `FrameDigest`, the key of the inbound journal: nyx-android's `FrameDigestTest`.
struct FrameDigestTests {
  @Test("should be the SHA-256 of the frame in lower-case hex")
  func sha256InLowerCaseHex() {
    // The well-known digest of "abc"
    #expect(
      FrameDigest.of("abc") == "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
  }

  @Test("should be the same for the same frame and differ for another")
  func sameForTheSameFrame() {
    #expect(FrameDigest.of("frame-1") == FrameDigest.of("frame-1"))
    #expect(FrameDigest.of("frame-1") != FrameDigest.of("frame-2"))
  }

  @Test("should be 64 hex characters whatever the frame")
  func alwaysSixtyFourCharacters() {
    for frame in ["", "a", String(repeating: "x", count: 10_000), "šđčćž"] {
      let digest = FrameDigest.of(frame)
      #expect(digest.count == 64)
      #expect(digest.allSatisfy { $0.isHexDigit && !$0.isUppercase })
    }
  }
}
