import Testing

@testable import NyxAppCore

struct AppLicencesTests {
  @Test("should hold the notices of the app, then the texts of go-pt's modules")
  func holdsNoticesAndGoTexts() throws {
    let text = AppLicences.text
    let notices = try #require(text.range(of: "# Third-party notices"))
    let goTexts = try #require(text.range(of: "github.com/pion/dtls/v3 v3.1.14 (MIT)\n"))

    #expect(notices.lowerBound == text.startIndex)
    #expect(goTexts.lowerBound > notices.upperBound)
  }

  @Test("should cut the text into blocks the screen draws one by one")
  func blocksAreSmall() {
    #expect(AppLicences.blocks.count > 1_000)
    #expect(
      AppLicences.blocks.allSatisfy {
        if case .code(let text) = $0 { return text.split(separator: "\n").count <= 40 }
        return true
      })
  }
}
