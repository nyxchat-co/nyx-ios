import Foundation
import NyxLogicTestSupport
import Testing
import UniformTypeIdentifiers

@testable import NyxShareCore

/// `ShareItemParser`: nyx-android's `ShareIntentParserTest` over what an iOS share offers, a list
/// of providers each with its registered types. The cases whose input has no iOS form are listed
/// in parity.md (Not ported in the share port).
@Suite
struct ShareIntentParserTests {
  private func provider(_ types: UTType..., name: String? = nil) -> ShareProviderInfo {
    ShareProviderInfo(types: types, suggestedName: name)
  }

  private func files(_ steps: [ShareStep]) -> [(provider: Int, route: ShareManifest.Route)] {
    steps.compactMap { step in
      if case .file(let provider, _, let route, _) = step { return (provider, route) }
      return nil
    }
  }

  @Test("should take one content URI of a SEND and route an image to the photo path")
  func oneImageGoesToThePhotoPath() throws {
    let steps = ShareItemParser.plan([provider(.jpeg, .image)])

    let file = try #require(files(steps).first)
    #expect(steps.count == 1)
    #expect(file.route == .media)
    guard case .file(_, let type, _, _) = steps[0] else {
      Issue.record("not a file")
      return
    }
    #expect(type == .jpeg, "the file is read as the first image type the provider registers")
  }

  @Test(
    "should route by the provider's claimed type, a video to the photo path and a pdf to documents")
  func routesByTheClaimedType() {
    let steps = ShareItemParser.plan([provider(.mpeg4Movie), provider(.pdf)])

    #expect(files(steps).map(\.route) == [.media, .document])
  }

  @Test("should treat a provider that throws when asked its type as a document")
  func aProviderWithNoConcreteTypeIsADocument() {
    // The iOS form: a provider whose only type is the generic data type
    let steps = ShareItemParser.plan([provider(.data)])

    #expect(files(steps).map(\.route) == [.document])
  }

  @Test("should take the URIs of a SEND_MULTIPLE in order, each once")
  func takesTheItemsInOrder() {
    // Every provider carries a file of its own, so none repeats
    let steps = ShareItemParser.plan([provider(.png), provider(.pdf), provider(.jpeg)])

    #expect(files(steps).map(\.provider) == [0, 1, 2])
  }

  @Test("should cap the items at the composer's selection limit")
  func capsTheItems() {
    let steps = ShareItemParser.plan((0..<25).map { _ in provider(.jpeg) })

    #expect(files(steps).count == ShareLimits.maxItems)
    #expect(files(steps).map(\.provider) == Array(0..<ShareLimits.maxItems))
  }

  @Test("should refuse file URIs")
  func refusesFileURLs() {
    // A provider that offers only the URL of a file would have the extension read a path the
    // sender chose
    #expect(ShareItemParser.plan([provider(.fileURL)]).isEmpty)
    #expect(ShareItemParser.plan([provider(.fileURL, .url)]).isEmpty)
  }

  @Test("should keep the acceptable URIs of a list and drop the rest")
  func keepsTheAcceptableOnes() {
    let steps = ShareItemParser.plan([provider(.fileURL), provider(.jpeg), provider(.item)])

    #expect(files(steps).map(\.provider) == [1])
    #expect(steps.count == 1)
  }

  @Test("should take the text of a plain text share")
  func takesPlainText() {
    let steps = ShareItemParser.plan([provider(.plainText, .utf8PlainText)])

    #expect(steps == [.text(provider: 0)])
    #expect(
      ShareItemParser.text(from: ["https://example.com read this"])
        == "https://example.com read this")
  }

  @Test("should take both the stream and the text of a share that has both")
  func takesBoth() {
    let steps = ShareItemParser.plan([provider(.jpeg), provider(.plainText)])

    #expect(files(steps).map(\.provider) == [0])
    #expect(steps.contains(.text(provider: 1)))
  }

  @Test("should take the text when the only stream was refused")
  func takesTheTextWhenTheStreamWasRefused() {
    let steps = ShareItemParser.plan([provider(.fileURL), provider(.plainText)])

    #expect(steps == [.text(provider: 1)])
  }

  @Test("should cap a very long text")
  func capsALongText() {
    let text = ShareItemParser.text(from: [
      String(repeating: "x", count: ShareLimits.maxTextCharacters * 3)
    ])

    #expect(text?.utf16.count == ShareLimits.maxTextCharacters)
  }

  @Test("should treat a blank text as nothing")
  func blankTextIsNothing() {
    #expect(ShareItemParser.text(from: ["  \n "]) == nil)
    #expect(ShareItemParser.text(from: []) == nil)
  }

  @Test("should return null for no intent, another action or an empty share")
  func nothingIsRefused() {
    #expect(ShareItemParser.plan([]).isEmpty)
    #expect(ShareItemParser.plan([provider()]).isEmpty, "a provider that registers no type")
    #expect(ShareItemParser.plan([provider(.item), provider(.directory)]).isEmpty)
  }

  @Test("should never put a URI or the text in the string form of what it returns")
  func stringFormCarriesNoName() {
    let steps = ShareItemParser.plan([
      provider(.jpeg, name: "secret holiday.jpg"), provider(.plainText),
    ])

    let described = "\(steps)" + String(reflecting: steps) + steps.map(\.description).joined()
    #expect(!described.contains("secret"))
    #expect(steps.map(\.description) == ["file(media)", "text"])
  }

  // The cases of the iOS input that Android's list has no counterpart for

  @Test("a web link becomes text, whatever else its provider registers")
  func aLinkIsText() {
    let steps = ShareItemParser.plan([provider(.url)])

    #expect(steps == [.link(provider: 0)])
  }

  @Test("audio is a document, never media")
  func audioIsADocument() {
    let steps = ShareItemParser.plan([provider(.mpeg4Audio, .audio)])

    #expect(files(steps).map(\.route) == [.document])
  }

  @Test("a plain text file, which also registers its file URL, is a document")
  func aTextFileIsADocument() {
    let steps = ShareItemParser.plan([provider(.plainText, .fileURL)])

    #expect(files(steps).map(\.route) == [.document])
  }

  @Test("the text and the links are joined by a new line, in order")
  func joinsTheParts() {
    #expect(
      ShareItemParser.text(from: ["look", "https://example.com"]) == "look\nhttps://example.com")
  }

  @Test("the text is cut between characters, never through one")
  func cutsOnACharacterBoundary() throws {
    // An emoji is two UTF-16 units: the one that would straddle the limit is dropped whole
    let text = try #require(
      ShareItemParser.text(from: [
        String(repeating: "x", count: ShareLimits.maxTextCharacters - 1) + "😀"
      ]))

    #expect(text == String(repeating: "x", count: ShareLimits.maxTextCharacters - 1))
  }

  @Test("a text file is read up to the byte limit only, whatever follows it")
  func readsOnlyTheStartOfATextFile() throws {
    // Given a text far past the limit, with bytes after it that are no UTF-8: a read of the whole
    // file would find no text at all
    let folder = TemporaryFolder("ShareTextFile")
    try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
    let url = folder.url.appending(path: "text.txt", directoryHint: .notDirectory)
    var bytes = Data(repeating: UInt8(ascii: "x"), count: ShareLimits.maxTextBytes)
    bytes.append(Data(repeating: 0xFF, count: 4_000_000))
    try bytes.write(to: url)

    // When
    let text = ShareItemParser.text(inFileAt: url)

    // Then
    #expect(text == String(repeating: "x", count: ShareLimits.maxTextBytes))
  }

  @Test("a character the byte limit cuts in two is dropped, and a short file is read whole")
  func dropsACutCharacter() throws {
    let folder = TemporaryFolder("ShareTextFile")
    try FileManager.default.createDirectory(at: folder.url, withIntermediateDirectories: true)
    func read(_ data: Data) throws -> String? {
      let url = folder.url.appending(path: UUID().uuidString, directoryHint: .notDirectory)
      try data.write(to: url)
      return ShareItemParser.text(inFileAt: url)
    }
    let filler = Data(repeating: UInt8(ascii: "a"), count: ShareLimits.maxTextBytes - 2)

    // A 3-byte character with its last byte beyond the limit, and a 4-byte one with two
    #expect(try read(filler + Data("\u{20AC}".utf8)) == String(repeating: "a", count: filler.count))
    #expect(
      try read(filler + Data("\u{1F600}".utf8)) == String(repeating: "a", count: filler.count))
    // One that fits is kept
    #expect(
      try read(filler.dropLast() + Data("\u{00E9}".utf8)) == String(
        repeating: "a", count: filler.count - 1) + "\u{00E9}")
    // A short text is whole, and so is its byte order mark gone
    #expect(try read(Data("\u{FEFF}hello \u{1F600}".utf8)) == "hello \u{1F600}")
    #expect(try read(Data([0xFF, 0xFE, 0x00])) == nil)
    #expect(ShareItemParser.text(inFileAt: folder.url.appending(path: "missing")) == nil)
  }

  @Test("a suggested name is cut at the name limit, and an empty one is none")
  func cutsTheName() {
    let long = String(repeating: "n", count: ShareLimits.maxNameCharacters + 40)

    #expect(ShareItemParser.displayName(long)?.count == ShareLimits.maxNameCharacters)
    #expect(ShareItemParser.displayName("") == nil)
    #expect(ShareItemParser.displayName(nil) == nil)
  }
}
