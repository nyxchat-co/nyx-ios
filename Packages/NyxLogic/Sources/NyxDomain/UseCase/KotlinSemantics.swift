import Foundation
import NyxFoundation
import NyxProtocol

// The Kotlin rules the use cases and handlers compare, key, search, sort and describe by, so a
// frame or a query reads on iOS as it reads on Android.
//
// Swift's `String` equality and hashing go by canonical equivalence (`"\u{E9}"` is `"e\u{301}"`,
// the Kelvin sign is `K`), and its `contains` matches whole grapheme clusters, where Kotlin's
// `==`, its map keys and its `contains` go by UTF-16 code units. A sender DID, a message id and a
// conversation id are therefore compared and keyed on their code units here. Each rule that
// `KotlinText` holds is spelled here as a `String` member that calls it, so it lives once.

extension String {
  /// Kotlin's `==`: the same code units (`KotlinText.equals(_:_:)`).
  func isSameText(as other: String) -> Bool {
    KotlinText.equals(self, other)
  }

  /// Kotlin's `contains(other)`: `other`'s UTF-16 code units appear in a row in this text. Every
  /// text contains the empty text.
  func containsText(_ other: String) -> Bool {
    let needle = Array(other.utf16)
    if needle.isEmpty { return true }
    let haystack = Array(utf16)
    guard needle.count <= haystack.count else { return false }
    for start in 0...(haystack.count - needle.count)
    where haystack[start..<(start + needle.count)].elementsEqual(needle) {
      return true
    }
    return false
  }

  /// Kotlin's `trim()`: without the whitespace at either end (`KotlinText.trim(_:)`).
  var kotlinTrimmed: String { KotlinText.trim(self) }

  /// Kotlin's `length`: the number of UTF-16 code units (`KotlinText.length(_:)`).
  var kotlinLength: Int { KotlinText.length(self) }
}

/// Kotlin's `distinct()` over texts: each once, by its code units, where it first stands. Public
/// for the data layer, whose repositories list DIDs as Android's do.
public func distinctTexts(_ texts: [String]) -> [String] {
  var seen = Set<CodeUnitKey>()
  return texts.filter { seen.insert(CodeUnitKey($0)).inserted }
}

/// The value of `dictionary` whose key is `key`, code unit for code unit, as a Kotlin map looks a
/// key up.
func value<Value>(in dictionary: [String: Value], forText key: String) -> Value? {
  dictionary.first { $0.key.isSameText(as: key) }?.value
}

extension Array {
  /// Kotlin's `sortedWith`: sorted by `areInIncreasingOrder`, elements that compare equal in the
  /// order they stood, as Kotlin's sort is stable.
  func stableSorted(by areInIncreasingOrder: (Element, Element) -> Bool) -> [Element] {
    enumerated()
      .sorted { lhs, rhs in
        if areInIncreasingOrder(lhs.element, rhs.element) { return true }
        if areInIncreasingOrder(rhs.element, lhs.element) { return false }
        return lhs.offset < rhs.offset
      }
      .map(\.element)
  }
}

/// Kotlin's `Throwable.message` for `error`, which a use case's result carries as diagnostic text:
/// the name of a `NameOnlyError`, an `AppError`'s message, a `LocalizedError`'s description, or the
/// description of an error type that writes one; nil for any other error, as a Kotlin exception
/// without a message has none.
/// Public for the data layer, whose repositories build Android's `"…: ${e.message}"` texts too.
public func throwableMessage(_ error: any Error) -> String? {
  if let named = error as? any NameOnlyError { return named.failureName }
  if let appError = error as? AppError { return appError.message }
  if let localized = error as? any LocalizedError, let description = localized.errorDescription {
    return description
  }
  // Checked on the metatype: every error bridges to `NSError`, which the compiler takes to be
  // `CustomStringConvertible`, while at run time a Swift error that does not conform answers false.
  let errorType = type(of: error)
  guard errorType is any CustomStringConvertible.Type else { return nil }
  return String(describing: error)
}

/// Kotlin's `e.javaClass.simpleName` for `error`, what a log may say about a failure whose message
/// can carry identifiers: the name of a `NameOnlyError`, the Android class name of an `AppError`'s
/// kind, the name of a `GroupFailure` (also when it is the cause of an `AppError`), or the error's
/// type name. Never the error's message or its values.
public func errorTypeName(_ error: any Error) -> String {
  if let named = error as? any NameOnlyError { return named.failureName }
  if let reason = error as? GroupFailure { return reason.name }
  if let appError = error as? AppError {
    if let reason = appError.cause as? GroupFailure { return reason.name }
    return appError.kind.rawValue
  }
  return String(describing: type(of: error))
}

extension AppResult {
  /// The error of a repository's result that has no value, Kotlin's `exceptionOrNull()` on the
  /// `kotlin.Result` Android's repository returns: the `AppError` of a failure, and a general error
  /// for `.loading`, which no repository answers but which holds no value either.
  var failure: AppError? {
    switch self {
    case .success: nil
    case .error(let error): error
    case .loading: .generalError(message: "Result is still loading")
    }
  }
}
