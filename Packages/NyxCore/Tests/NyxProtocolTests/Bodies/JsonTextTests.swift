import Testing

@testable import NyxProtocol

/// `JsonText`, the bound and the strictness check a peer's JSON text passes before the reader
/// takes it, with Android's own answers for the same texts in `ReplyToFixtureTests`.
struct JsonTextTests {
  @Test("depth counts brackets outside strings only, and the bound is 64")
  func depthCountsBracketsOutsideStrings() {
    #expect(!JsonText.exceedsDepth(String(repeating: "[", count: 64)))
    #expect(JsonText.exceedsDepth(String(repeating: "[", count: 65)))
    // Brackets inside a string do not nest, an escaped quote does not end it
    #expect(!JsonText.exceedsDepth("\"" + String(repeating: "[", count: 100) + "\""))
    #expect(!JsonText.exceedsDepth(#""\"# + String(repeating: "[", count: 100) + #"""#))
    // A string that never ends hides the rest
    #expect(!JsonText.exceedsDepth("\"" + String(repeating: "[", count: 100)))
    #expect(JsonText.exceedsDepth(String(repeating: "[", count: 10_000)))
  }

  @Test("a closing bracket makes room for the next one")
  func aClosingBracketMakesRoom() {
    let text = String(repeating: "[]", count: 1_000)
    #expect(!JsonText.exceedsDepth(text))
  }

  @Test("strict text keeps to structure, numbers, whitespace and true, false and null")
  func strictText() {
    #expect(JsonText.isStrictBounded(#"{"a":[1,-2.5e3,true,false,null,"x"]}"#))
    #expect(JsonText.isStrictBounded(" \n\t{} "))
    #expect(!JsonText.isStrictBounded("{a:1}"))
    #expect(!JsonText.isStrictBounded("{'a':1}"))
    #expect(!JsonText.isStrictBounded(#"{"a":1;"b":2}"#))
    #expect(!JsonText.isStrictBounded(#"{"a"=1}"#))
    #expect(!JsonText.isStrictBounded(#"{"a":TRUE}"#))
    #expect(!JsonText.isStrictBounded(#"{"a":nul}"#))
    #expect(!JsonText.isStrictBounded(#"{"a":1} // c"#))
    #expect(!JsonText.isStrictBounded(#"{"a":+1}"#))
  }

  @Test("a string that never ends is not strict")
  func anUnendingStringIsNotStrict() {
    #expect(!JsonText.isStrictBounded(#"{"a":"x"#))
    #expect(!JsonText.isStrictBounded(#"{"a":"\"#))
  }

  @Test("a number may be written in any script's digits, as Character.isDigit reads them")
  func digitsOfAnyScript() {
    #expect(JsonText.isStrictBounded(#"{"a":١٢٣}"#))
    #expect(JsonText.isStrictBounded(#"{"a":１２}"#))
  }

  @Test("a letter outside the Basic Multilingual Plane is no word")
  func aLetterOutsideTheBmp() {
    #expect(!JsonText.isStrictBounded(#"{"a":😀}"#))
    #expect(!JsonText.isStrictBounded(#"{"a":𝐀}"#))
    #expect(!JsonText.isStrictBounded(#"{"a":é}"#))
  }

  @Test("text deeper than the bound is not strict")
  func deeperTextIsNotStrict() {
    #expect(JsonText.isStrictBounded(String(repeating: "[", count: 64)))
    #expect(!JsonText.isStrictBounded(String(repeating: "[", count: 65)))
  }
}
