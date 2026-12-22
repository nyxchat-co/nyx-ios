/// What a secret code may be.
public enum HiddenCodePolicy {
  public static let minLength = 4
  public static let maxLength = 8

  /// How many distinct wrong candidates of a code's shape `HiddenCodeRepository.matches(_:)`
  /// answers in one unlocked session before it answers false to everything until the next lock.
  /// The same wrong candidate typed again does not count, and neither does a query that is not a
  /// code's shape.
  public static let maxFailedGuesses = 20

  /// Four to eight ASCII digits, counted in UTF-16 code units as Kotlin's `String.length` does.
  public static func isValid(_ code: String) -> Bool {
    (minLength...maxLength).contains(code.utf16.count)
      && code.utf16.allSatisfy { (0x30...0x39).contains($0) }
  }
}
