import Testing

@testable import NyxArchiveFormat

struct AndroidBase64Tests {
  @Test("should encode with padding and no line breaks")
  func encodes() {
    #expect(AndroidBase64.encode([]) == "")
    #expect(AndroidBase64.encode([0x66]) == "Zg==")
    #expect(AndroidBase64.encode([0x66, 0x6F]) == "Zm8=")
    #expect(AndroidBase64.encode(Array("foo".utf8)) == "Zm9v")
    #expect(AndroidBase64.encode([0, 1, 0xFF, 0x7F, 0x80]) == "AAH/f4A=")
    let long = AndroidBase64.encode([UInt8](repeating: 0xAB, count: 300))
    #expect(!long.contains("\n"))
    #expect(long.count == 400)
  }

  @Test("should decode what it encodes, for every length")
  func roundTrips() {
    for length in 0..<70 {
      let bytes = (0..<length).map { UInt8(truncatingIfNeeded: $0 &* 53 &+ 11) }
      #expect(AndroidBase64.decode(AndroidBase64.encode(bytes)) == bytes, "\(length)")
    }
  }

  @Test("should decode as android.util.Base64 does: padding optional, foreign bytes skipped")
  func decodesLikeAndroid() {
    #expect(AndroidBase64.decode("Zg") == [0x66])
    #expect(AndroidBase64.decode("Zm8") == [0x66, 0x6F])
    #expect(AndroidBase64.decode("Zm9v\n") == Array("foo".utf8))
    #expect(AndroidBase64.decode("Zm 9v") == Array("foo".utf8))
    #expect(AndroidBase64.decode("Zg==") == [0x66])
    #expect(AndroidBase64.decode("Zm8=") == [0x66, 0x6F])
    #expect(AndroidBase64.decode("") == [])
  }

  @Test("should refuse what android.util.Base64 refuses")
  func refusesLikeAndroid() {
    #expect(AndroidBase64.decode("A") == nil)  // one character is not a byte
    #expect(AndroidBase64.decode("=") == nil)
    #expect(AndroidBase64.decode("A=") == nil)
    #expect(AndroidBase64.decode("Zg=") == nil)  // one padding where two are due
    #expect(AndroidBase64.decode("Zg=A") == nil)
    #expect(AndroidBase64.decode("Zm8=A") == nil)  // data after the padding
    #expect(AndroidBase64.decode("Zm8==") == nil)
    #expect(AndroidBase64.decode("Zm9v=") == nil)
  }
}
