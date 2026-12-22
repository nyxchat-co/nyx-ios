import Testing

@testable import NyxFoundation

/// `java.util.Base64`'s basic decoder, which `LinkPreviewCodec` reads a thumbnail with, on literals
/// (`LinkPreviewFixtureTests` runs it over the spellings Android's own decoder answered for).
struct JavaBase64Tests {
  @Test("a padded group decodes, with or without its padding")
  func paddingIsOptional() {
    #expect(JavaBase64.decode("TWE=") == Array("Ma".utf8))
    #expect(JavaBase64.decode("TWE") == Array("Ma".utf8))
    #expect(JavaBase64.decode("TQ==") == Array("M".utf8))
    #expect(JavaBase64.decode("TQ") == Array("M".utf8))
    #expect(JavaBase64.decode("TWFu") == Array("Man".utf8))
    #expect(JavaBase64.decode("") == [])
  }

  @Test("the unused low bits of the last character are ignored")
  func lowBitsAreIgnored() {
    #expect(JavaBase64.decode("TR==") == Array("M".utf8))
  }

  @Test("a character outside the standard alphabet fails, and so does white space")
  func onlyTheAlphabet() {
    #expect(JavaBase64.decode("TW-u") == nil)
    #expect(JavaBase64.decode("TW_u") == nil)
    #expect(JavaBase64.decode("TWFu\n") == nil)
    #expect(JavaBase64.decode("TW Fu") == nil)
    #expect(JavaBase64.decode("TWFé") == nil)
  }

  @Test("a stray, early or extra padding fails")
  func strayPadding() {
    #expect(JavaBase64.decode("T") == nil)
    #expect(JavaBase64.decode("TWFuT") == nil)
    #expect(JavaBase64.decode("=WFu") == nil)
    #expect(JavaBase64.decode("T=Fu") == nil)
    #expect(JavaBase64.decode("TQ=") == nil)
    #expect(JavaBase64.decode("TQ=A") == nil)
    #expect(JavaBase64.decode("TQ===") == nil)
    #expect(JavaBase64.decode("TWE==") == nil)
    #expect(JavaBase64.decode("TWE=A") == nil)
    #expect(JavaBase64.decode("====") == nil)
  }

  @Test("encode writes the standard alphabet with padding and no line breaks")
  func encodes() {
    #expect(JavaBase64.encode(Array("Ma".utf8)) == "TWE=")
    #expect(JavaBase64.encode([UInt8](repeating: 0xFB, count: 100)).contains("\n") == false)
    #expect(JavaBase64.encode([0xFB, 0xFF]) == "+/8=")
  }
}
