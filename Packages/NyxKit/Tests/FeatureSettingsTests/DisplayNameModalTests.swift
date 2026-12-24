import NyxFoundation
import Testing

@testable import FeatureSettings

struct DisplayNameModalTests {
  private static let max = AppConstants.Validation.maxDisplayNameLength

  @Test("should allow saving only a changed name that is not blank and not too long")
  func canSave() {
    let cases: [(current: String, draft: String, expected: Bool)] = [
      ("Alice", "Alice", false),
      ("Alice", "  Alice  ", false),
      ("Alice", "", false),
      ("Alice", "   ", false),
      ("Alice", "Bob", true),
      ("Alice", String(repeating: "a", count: Self.max), true),
      ("Alice", String(repeating: "a", count: Self.max + 1), false),
    ]

    for c in cases {
      #expect(
        DisplayNameModal.canSave(currentName: c.current, draft: c.draft, pictureChanged: false)
          == c.expected,
        "\(c.current) -> \(c.draft)")
    }
  }

  @Test("a new picture may be saved with the same name, but not without a name")
  func canSavePicture() {
    #expect(DisplayNameModal.canSave(currentName: "Alice", draft: "Alice", pictureChanged: true))
    #expect(!DisplayNameModal.canSave(currentName: "Alice", draft: " ", pictureChanged: true))
  }
}
