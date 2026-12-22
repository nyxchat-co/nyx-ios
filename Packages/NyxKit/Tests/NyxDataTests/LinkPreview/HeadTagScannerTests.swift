import Testing

@testable import NyxData

/// `HeadTagScanner`: nyx-android's `HeadTagScannerTest`, case for case, then the Swift side of the
/// port (code unit offsets, the charset names).
@Suite
struct HeadTagScannerTests {
  @Test("reads the title, description and image from og tags first")
  func readsOgTagsFirst() {
    let meta = HeadTagScanner.scan(
      """
      <html><head><title>Plain</title>
      <meta name="description" content="plain desc">
      <meta name="twitter:title" content="Tw">
      <meta property="og:title" content="OG title">
      <meta property="og:description" content="OG desc">
      <meta property="og:image" content="https://example.org/i.jpg">
      <meta name="twitter:image" content="https://example.org/t.jpg"></head><body>x</body></html>
      """)

    #expect(meta.title == "OG title")
    #expect(meta.description == "OG desc")
    #expect(meta.image == "https://example.org/i.jpg")
  }

  @Test("falls back to twitter and then to the plain title and description")
  func fallsBackToTwitterThenPlain() {
    let twitter = HeadTagScanner.scan(
      #"<head><meta name="twitter:title" content="Tw"><title>Plain</title></head>"#)
    let plain = HeadTagScanner.scan(
      #"<head><title> Plain  title </title><meta name="description" content="d"></head>"#)

    #expect(twitter.title == "Tw")
    #expect(plain.title == "Plain title")
    #expect(plain.description == "d")
  }

  @Test("reads unquoted and single-quoted attributes")
  func readsUnquotedAndSingleQuoted() {
    let meta = HeadTagScanner.scan(
      "<head><meta property=og:title content=Hello><meta property='og:description' content='It''s'></head>"
    )

    #expect(meta.title == "Hello")
  }

  @Test("works without a closing head, stopping at body")
  func worksWithoutAClosingHead() {
    let meta = HeadTagScanner.scan(
      #"<html><meta property="og:title" content="T"><body><meta property="og:description" content="late">"#
    )

    #expect(meta.title == "T")
    #expect(meta.description == nil)
  }

  @Test("ignores a meta tag inside a script or a comment")
  func ignoresAMetaInAScriptOrAComment() {
    let meta = HeadTagScanner.scan(
      """
      <head><script>var s = '<meta property="og:title" content="Evil">';</script>
      <!-- <meta property="og:title" content="Commented"> --><title>Real</title></head>
      """)

    #expect(meta.title == "Real")
  }

  @Test("decodes named and numeric entities and leaves unknown ones alone")
  func decodesEntities() {
    let meta = HeadTagScanner.scan(
      #"<head><meta property="og:title" content="A &amp; B &#33; &#x41; &nosuch; &lt;"></head>"#)

    #expect(meta.title == "A & B ! A &nosuch; <")
  }

  @Test("an ampersand with no semicolon in reach is kept and costs no scan to the end")
  func anAmpersandWithNoSemicolonCostsNoScan() {
    let noEnd = "&" + String(repeating: "a", count: 100_000)
    let start = ContinuousClock.now
    let decoded = HeadTagScanner.decodeEntities(noEnd)

    #expect(Array(decoded.utf8) == Array(noEnd.utf8))
    #expect(ContinuousClock.now - start < .seconds(2), "took too long")
  }

  @Test("strips control and bidi characters")
  func stripsControlAndBidiCharacters() {
    let meta = HeadTagScanner.scan("<head><title>a\u{07}b\u{202E}c\u{2066}d</title></head>")

    #expect(meta.title == "abcd")
  }

  @Test("cuts to the title and description limits")
  func cutsToTheLimits() {
    let meta = HeadTagScanner.scan(
      "<head><title>\(String(repeating: "t", count: 900))</title><meta name=\"description\" content=\"\(String(repeating: "d", count: 900))\"></head>"
    )

    #expect(meta.title?.utf16.count == 200)
    #expect(meta.description?.utf16.count == 300)
  }

  @Test("a long run of unclosed tags is linear")
  func aLongRunOfUnclosedTagsIsLinear() {
    let hostile =
      "<head>" + String(repeating: "<meta ", count: 60_000)
      + String(repeating: "<a ", count: 60_000) + String(repeating: "<!--", count: 20_000)
    let start = ContinuousClock.now
    _ = HeadTagScanner.scan(hostile)
    _ = HeadTagScanner.scan("<head>" + String(repeating: "<meta content=\"", count: 60_000))
    _ = HeadTagScanner.scan("<head><title>" + String(repeating: "&", count: 300_000))

    #expect(ContinuousClock.now - start < .seconds(5), "took too long")
  }

  @Test("sniffs the charset from the meta tag")
  func sniffsTheCharsetFromTheMetaTag() {
    #expect(
      HeadTagScanner.sniffCharset(Array(#"<meta charset="windows-1251">"#.utf8)) == "windows-1251")
    #expect(
      HeadTagScanner.sniffCharset(
        Array(
          #"<meta http-equiv="Content-Type" content="text/html; charset=iso-8859-2">"#.utf8))
        == "iso-8859-2")
    #expect(HeadTagScanner.sniffCharset(Array("<html>".utf8)) == nil)
  }

  @Test("a title is cut by code points, so a surrogate pair is never split")
  func aTitleIsCutByCodePoints() {
    let emoji = "\u{1F600}"
    let meta = HeadTagScanner.scan(
      "<head><title>\(String(repeating: emoji, count: 250))</title></head>")

    #expect(meta.title?.unicodeScalars.count == 200)
  }

  @Test("a numeric entity names a code point, a surrogate or one past U+10FFFF stays as written")
  func numericEntityBounds() {
    #expect(HeadTagScanner.decodeEntities("&#x1F600;") == "\u{1F600}")
    #expect(HeadTagScanner.decodeEntities("&#xD800;") == "&#xD800;")
    #expect(HeadTagScanner.decodeEntities("&#x110000;") == "&#x110000;")
  }
}
