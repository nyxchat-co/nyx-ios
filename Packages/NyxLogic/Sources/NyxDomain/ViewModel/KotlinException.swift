/// An error that is only its message: Kotlin's `Exception(message)`, which an Android view model
/// builds to hand a use case's error text to `handleError`. `toAppError()` makes it an unknown
/// error with that message.
public struct KotlinException: Error, Sendable, Hashable, CustomStringConvertible {
  public let message: String

  public init(_ message: String) {
    self.message = message
  }

  public var description: String { message }
}
